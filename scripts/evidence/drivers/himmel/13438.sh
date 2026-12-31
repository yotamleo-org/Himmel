#!/usr/bin/env bash
# evidence: the hourly job ends with code 0 and removes a merged worktree while the unlanded-work report of the same repository hangs.
# not-shown: inventory import (stubbed), the armed cron job, the three-day report alarm, or the real 600s and 1800s limits, which a stand-in shortens (https://www.gnu.org/software/coreutils/manual/html_node/timeout-invocation.html)
# verify: fix
# feature: housekeeping
# mutate: scripts/worktree.sh::NO_ACCOUNTING=1; shift
set -u
export HIMMEL_SECRETS_KEYRING=off

repo="${EVIDENCE_REPO:-$PWD}"

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

tmp="$(mktemp -d "${TMPDIR:?}/ev13438.XXXXXX")" || fail "mktemp failed" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$tmp"' EXIT
tmp="$(cd "$tmp" && pwd -P)"
main="$tmp/main"; wt="$tmp/wt-merged"; bin="$tmp/bin"
mkdir -p "$bin" "$tmp/home" "$tmp/handover"

git init -q --initial-branch=main "$main" || fail "the fixture repository could not be made"
git -C "$main" config user.email fixture@example.invalid
git -C "$main" config user.name fixture
git -C "$main" config commit.gpgsign false
git -C "$main" commit -q --allow-empty -m base || fail "the fixture commit failed"
git -C "$main" remote add origin https://github.com/owner/repo.git
git -C "$main" update-ref refs/remotes/origin/main main
git -C "$main" worktree add -q "$wt" -b feat/merged || fail "the fixture worktree could not be added"
git -C "$wt" commit -q --allow-empty -m work || fail "the fixture work commit failed"
tip="$(git -C "$wt" rev-parse HEAD)"
mkdir -p "$main/scripts"
printf 'exec sleep 300\n' >"$main/scripts/unlanded-work.sh"

cat >"$bin/gh" <<STUB
#!/usr/bin/env bash
case "\$*" in
    *"repo view"*) echo owner/repo ;;
    *"api --paginate repos/owner/repo/pulls"*) printf 'owner/repo\tfeat/merged\tmerged\t$tip\n' ;;
esac
exit 0
STUB
cat >"$bin/timeout" <<STUB
#!/usr/bin/env bash
[ "\$1" != -k ] || shift 2
shift
exec "$(command -v timeout)" -k 1 45 "\$@"
STUB
printf '#!/usr/bin/env bash\nexit 0\n' >"$bin/notify"
chmod +x "$bin"/*
: >"$tmp/import-work.mjs"

out="$(env PATH="$bin:$PATH" HOME="$tmp/home" FORGE=github HANDOVER_DIR="$tmp/handover" HIMMEL_WORKTREE_LOG_DIR="$tmp/wtlogs" \
    STATE_FEED_STATE_DIR="$tmp/state" STATE_FEED_RUNNER_DIR="$tmp/runner" STATE_FEED_PLAN_DIR="$tmp/no-plan" STATE_FEED_MIRROR_DIR="$tmp/mirror" \
    STATE_FEED_IMPORT_WORK="$tmp/import-work.mjs" \
    CADENCE_ALERT_FILE="$tmp/alerts.log" CADENCE_ALERT_DEDUPE_DIR="$tmp/sent" CADENCE_ALERT_SEND_CMD="$bin/notify" \
    bash "$repo/scripts/state/state-feed-cadence.sh" run-hourly --repo "$main" 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E 'prune summary|state-feed:|OK clean-garden' | sed "s|$tmp|<tmp>|g"
echo "run-hourly rc=$rc"

[ "$rc" -eq 0 ] || fail "the hourly job failed"
printf '%s\n' "$out" | grep -q 'prune summary — 1 pruned' || fail "the log has no cleanup summary"
[ ! -d "$wt" ] || fail "the merged worktree is still there"
printf '%s\n' "$out" | grep -q 'daily worktree report ran out of time' || fail "the hanging report never ran into its limit"

echo "EVIDENCE-CLAIM holds"
