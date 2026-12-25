#!/usr/bin/env bash
# evidence: the judge-route check accepts a medium judge for the first verdict of an ordinary change, and still refuses medium for a protected change.
# verify: feature
# mutate: scripts/lib/verify-judge-route.mjs::!asks.every(row => row.asked.phase === 'first' && row.asked.delta_class === 'non-trust')
# not-shown: a live judge on a paid interface or in a thread (https://platform.claude.com/docs/en/build-with-claude/effort; the script asks the check with made-up routes, threads and repository)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
repo="$PWD"
tmp="$(mktemp -d "${TMPDIR:?}/ev-13877.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$tmp"' EXIT

export HOME="$tmp/home" HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_LANE_POLICY_PATH="$tmp/policy.json"
export HANDOVER_DIR="$tmp/handover" HIMMELCTL_CACHE_DIR="$tmp/cache" HIMMEL_TMP_ROOT="$tmp/disktmp"
export HIMMEL_ROUTE_LEDGER="$tmp/route-ledger.jsonl" USER_SLUG=tuser
export T3_SEND_BIN="$tmp/bin/t3" T3_FIXTURE_DIR="$tmp/threads"
unset CLAUDE_CODE_SESSION_ID HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_JUDGE HIMMEL_CONSOLE_RELAY HIMMEL_OPEN_FAMILIES HIMMEL_TEST_FIXTURE HIMMEL_BANK_STATUS_FILE
mkdir -p "$HOME" "$HANDOVER_DIR" "$HIMMELCTL_CACHE_DIR/launch-logs" "$HIMMEL_TMP_ROOT" "$T3_FIXTURE_DIR" "$tmp/bin" || fail "no made-up home"

fx="$tmp/fx"
mkdir -p "$fx"
(
    cd "$fx" \
        && git -c init.defaultBranch=main init -q \
        && git config user.email test@example.test && git config user.name test && git config commit.gpgsign false \
        && git remote add origin https://example.invalid/owner/fixture.git \
        && printf 'base\n' > app.sh && git add app.sh && git commit -qm "chore: base" \
        && git update-ref refs/remotes/origin/main HEAD \
        && git checkout -q -b feat/work && printf 'work\n' >> app.sh && git commit -qam "feat: work"
) || fail "no made-up repository"
head="$(git -C "$fx" rev-parse feat/work)"
export CR_LEDGER="$fx/.git/cr-critic-scores.jsonl" HIMMEL_REPO="$fx"

printf '%s\n' "#!/usr/bin/env bash" "cat \"\$T3_FIXTURE_DIR/\$3.json\"" > "$T3_SEND_BIN"
chmod +x "$T3_SEND_BIN"
printf '%s\n' '{"thread":{"threadId":"judge","providerInstanceId":"claudeAgent_console-judge","model":"claude-opus-5-5","createdBy":"agent"},"error":null}' > "$T3_FIXTURE_DIR/judge.json"
bash "$repo/scripts/cr/set-impl-family.sh" --model gpt-6.2-sol --source t3:author --actor launcher --worktree "$fx" > "$tmp/family" 2>&1 \
    || fail "the author family was not recorded: $(cat "$tmp/family")"

route() { node "$repo/scripts/lanes/route.mjs" ask --kind judge --phase first --delta-class "$1" --head "$head" --no-lanes --record | jq -er .route_id; }
ask() { (cd "$fx" && node "$repo/scripts/lib/verify-judge-route.mjs" --api-preflight "$1" "$head" anthropic claude-opus-5-5 medium feat/work "q-$1" t3:judge 2>&1); }

ordinary="$(route non-trust)" || fail "no ordinary route"
protected="$(route trust)" || fail "no protected route"

out="$(ask "$ordinary")"; rc=$?
echo "medium, ordinary change: rc=$rc $out"
[ "$rc" -eq 0 ] || fail "the ordinary change at medium is refused"
out="$(ask "$protected")"; rc=$?
echo "medium, protected change: rc=$rc $out"
[ "$rc" -eq 2 ] || fail "the protected change at medium is not refused"
case "$out" in *"below the effort"*) ;; *) fail "the refusal does not name the effort" ;; esac

echo "EVIDENCE-CLAIM holds"
