#!/usr/bin/env bash
# evidence: on a branch with no review rounds left, a signed judge GO at the tip lets the marker clear on the reader record of the reviewed head; without that GO, or without that record, it still refuses
# verify: fix
# mutate: scripts/cr/clear-review-marker.sh::[ "$jg_fixed_ok" != 1 ] || floor_head="$review_head"
# not-shown: a live headless floor review (https://docs.claude.com/en/docs/claude-code/headless), whose record is signed here by the reader's own signer from a fixture dispatch row, and the gate after a pull request exists
set -u
export HIMMEL_SECRETS_KEYRING=off

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

tree="$PWD"
[ -f "$tree/scripts/cr/clear-review-marker.sh" ] || fail "run this driver from the repository root"
w="$(mktemp -d "${TMPDIR:?}/ev-14474.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
r="$w/repo"; o="$w/origin.git"; records="$w/records"; h="$w/h"
mkdir -p "$r/scripts" "$records" "$h/.config/himmel" "$w/disktmp" "$w/bin" || fail "fixture dirs"
printf '%s\n' 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef > "$h/.config/himmel/go-hmac.key"
chmod 600 "$h/.config/himmel/go-hmac.key"
cat > "$w/bin/gh" <<'STUB'
#!/usr/bin/env bash
case " $* " in
    *" --head "*) exit 0 ;;
    *" pr list "*) echo '[]'; exit 0 ;;
esac
exit 1
STUB
chmod +x "$w/bin/gh"

unset HIMMEL_CONSOLE HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_JUDGE HIMMEL_CONSOLE_JUDGE_NOVERDICT HIMMEL_CONSOLE_RELAY
export HOME="$h" PATH="$w/bin:$PATH" HANDOVER_DIR="$records" USER_SLUG=tuser HIMMEL_TMP_ROOT="$w/disktmp" HIMMEL_REPO="$r"
unset CLAUDE_CODE_SESSION_ID CLAUDECODE
export CR_FLOOR_KEY_DIR="$w/keys" MERGE_BLOCK_ALERT_CMD="true"
export HIMMEL_POLICY_FOLLOWS_HOME="1"
. "$tree/scripts/lib/load-dotenv.sh" || fail "load-dotenv"
cfg_dir="$(_himmel_policy_dir)" || fail "policy dir"
mkdir -p "$cfg_dir" || fail "policy home"
printf '%s\n' '{"policy":{"CR_REQUIRE_CROSS_MODEL":"1","CR_FLOOR_FALLBACK":"claude-only"}}' > "$cfg_dir/config.json"
export CR_LEDGER="$r/.git/cr-critic-scores.jsonl"
export GIT_CONFIG_GLOBAL="$w/gitconfig" GIT_CONFIG_NOSYSTEM="1"

git init -q --bare -b main "$o" || fail "fixture origin"
git init -q -b main "$r" || fail "fixture repo"
cp -R "$tree/scripts/cr" "$tree/scripts/lib" "$tree/scripts/lint" "$tree/scripts/handover" "$tree/scripts/guardrails" "$r/scripts/" || fail "copy the gate"
cp "$tree/scripts/judge-dir.sh" "$tree/scripts/chokepoints.json" "$r/scripts/" || fail "copy judge-dir and chokepoints"
cd "$r" || fail "enter fixture"
step() { "$@" || fail "fixture step: $*"; }
advance() {
    printf '%s\n' "$1" >> a.txt || fail "fixture write"
    step git commit -qam "$1"
}
step git config user.email t
step git config user.name t
step git config commit.gpgsign false
printf 'a\n' > a.txt
step git add -A
step git commit -qm base
step git remote add origin "$o"
step git push -q origin main
step git fetch -q origin
step git checkout -qb feat/x
advance "first round"
first="$(git rev-parse HEAD)"
advance reviewed
reviewed="$(git rev-parse HEAD)"
advance "fix after the last round"
step git push -q origin feat/x
tip="$(git rev-parse HEAD)"

mark() {
    mkdir -p .git/cr-pending/feat
    printf '2026-01-01T00:00:00+00:00 | %s | full | origin | refs/heads/feat/x | %s | %s\n' "$1" "$o" "$(git rev-parse main)" > .git/cr-pending/feat/x
}
gate() {
    out="$(bash scripts/cr/clear-review-marker.sh 2>&1)"; rc=$?
    echo "   gate exit $rc"
    for phrase in "no critic responded" "gating on the reviewed head" "no floor artifact at" "accepting the context-free Claude floor review"; do
        case "$out" in *"$phrase"*) echo "   gate says: $phrase" ;; esac
    done
}
refused() {
    [ "$rc" -eq 14 ] || fail "$1: expected a refusal (14), got $rc"
    [ -f .git/cr-pending/feat/x ] || fail "$1: the marker was removed"
}

mkdir -p .git/cr-review-rounds/feat .git/cr-floor
printf '3\n' > .git/cr-review-rounds/feat/x.round
printf '%s\n' "$reviewed" > .git/cr-review-rounds/feat/x.head
printf '%s\n' "$first" > .git/cr-review-rounds/feat/x.head.prev
{
    printf '{"kind":"avail","branch":"feat/x","head":"%s","model":"codex","status":"ok"}\n' "$first"
    printf '{"kind":"avail","branch":"feat/x","head":"%s","model":"claude-floor","status":"ok"}\n' "$reviewed"
    printf '{"kind":"avail","branch":"feat/x","head":"%s","model":"codex","status":"unavailable","reason":"quota"}\n' "$reviewed"
    printf '{"kind":"finding","branch":"feat/x","head":"%s","model":"claude-floor","finding_id":"claude-floor-1","severity":"imp","file":"a.txt","line":2,"verdict":"fixed"}\n' "$reviewed"
} > "$CR_LEDGER"
node scripts/handover/claude-floor.mjs init-key > "$w/init.out" 2>&1 || fail "floor key init"
base="$(git rev-parse main)"
hash="$(git -c core.abbrev=10 diff --no-color --no-ext-diff "$base...$reviewed" | git hash-object --stdin)"
art=".git/cr-floor/$reviewed.json"
printf '{"schema":2,"head":"%s","base":"%s","diff_hash":"%s","session_id":"s-1","dispatch_id":"d-1","model":"claude-floor","family":"claude","same_model":true,"context_free":true,"findings":[]}\n' "$reviewed" "$base" "$hash" > "$w/art.json"
printf '{"id":"d-1","status":"completed","outcome":{"is_error":false,"session_id":"s-1"}}\n' > "$w/row.json"
node scripts/handover/claude-floor.mjs sign "$w/art.json" "$w/row.json" > "$art" || fail "signing the reader record"
mark "$tip"
printf 'SWEEP [claude-floor-1@%s] class=fixture-line :: sites=a.txt:2, scripts/judge-dir.sh\n' "$reviewed" > "$w/sweep.txt"
bash scripts/cr/write-verdicts.sh sweep --branch feat/x --from-file "$w/sweep.txt" > "$w/sweep.out" 2>&1 || fail "writing the sweep record"
echo "a reviewed head with a reader record, and a tip one fix later"

echo "1. no judge GO at the tip"
gate; refused "no GO"

echo "2. a signed judge GO at the tip"
ev_dir="$(bash scripts/judge-dir.sh 14474)" || fail "judge dir"
printf 'class: other\nclass-reason: fixture\n\nthe fix at %s is right\n' "$tip" > "$ev_dir/ev.md"
CLAUDE_CODE_SESSION_ID="11111111-2222-3333" bash scripts/handover/write-verdict.sh jq14474 GO "$tip" --branch feat/x --base main --evidence-file "$ev_dir/ev.md" --model claude-opus-5-6 --effort high > "$w/verdict.out" 2>&1 || fail "writing the verdict"
bash scripts/cr/review-round.sh judge-go --branch feat/x --head "$tip" > "$w/judge-go.out" 2>&1 || fail "judge-go refused the signed GO"
echo "   judge-go took the signed GO"

echo "3. the GO, but no reader record at the reviewed head"
mv "$art" "$w/art.kept"
gate; refused "no record"
case "$out" in *"no floor artifact at"*"$reviewed.json"*) ;; *) fail "the refusal does not name the reviewed head's record" ;; esac
mv "$w/art.kept" "$art"

echo "4. the GO and the record"
gate
[ "$rc" -eq 0 ] || fail "the signed GO and the reviewed head's record did not clear (rc $rc)"
[ ! -f .git/cr-pending/feat/x ] || fail "the marker is still there"

echo "5. a commit after the GO"
advance later
step git push -q origin feat/x
mark "$(git rev-parse HEAD)"
gate; refused "a GO at another head"

echo "EVIDENCE-CLAIM holds"
exit 0
