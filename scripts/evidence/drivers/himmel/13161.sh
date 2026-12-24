#!/usr/bin/env bash
# evidence: one state-feed pass reads the open PRs into observe.sh with --ingest-now and no chief document, releases expired holds even when the feed fails, and exits 1 on a failed feed; arm installs one every-5-minutes crontab entry and disarm removes it.
# verify: feature
# mutate: scripts/state/state-feed-cadence.sh::step=(--repo-dir
# not-shown: the live state database, GitHub, the real crontab and the station systemd timer; stand-in commands answer, see https://github.com/yotamleo-org/Himmel
# shellcheck disable=SC2016
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
cad="$PWD/scripts/state/state-feed-cadence.sh"
[ -f "$cad" ] || fail "no state-feed-cadence.sh"
w="$(mktemp -d "${TMPDIR:?}/ev-13161.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" "$w/runner" "$w/stub"

cat > "$w/stub/crontab" <<EOF
#!/usr/bin/env bash
if [ "\$1" = "-l" ]; then [ -s "$w/tab" ] && { cat "$w/tab"; exit 0; }; echo "no crontab for test" >&2; exit 1; fi
cat >"$w/tab"
EOF
printf '#!/usr/bin/env bash\nprintf "7\\tfeat/x\\tfalse\\tbot\\tfalse\\t2026-12-22T10:00:00Z\\t0\\tabc\\t2026-12-22T09:00:00Z\\t\\n"\n' > "$w/stub/gh"
printf '#!/usr/bin/env bash\necho "$*" >"%s/observe.args"\ncat >"%s/observe.stdin"\nexit "${STUB_OBSERVE_RC:-0}"\n' "$w" "$w" > "$w/stub/observe"
printf '#!/usr/bin/env bash\necho held >>"%s/hold.calls"\n' "$w" > "$w/stub/hold"
printf 'console.log("stub");\n' > "$w/stub/alert.ts"
printf '#!/usr/bin/env bash\nexit 0\n' > "$w/stub/notify"
chmod +x "$w"/stub/*

mkdir -p "$w/scripts/state" && : > "$w/scripts/state/state-feed-cadence.sh"
export HOME="$w/home" STATE_FEED_ROOT="$w" STATE_FEED_CRONTAB="$w/stub/crontab" STATE_FEED_RUNNER_DIR="$w/runner" STATE_FEED_GH_READ="$w/stub/gh" \
    STATE_FEED_OBSERVE="$w/stub/observe" STATE_FEED_HOLD_RELEASE="$w/stub/hold" STATE_FEED_RESET_ALERT="$w/stub/alert.ts" \
    CADENCE_ALERT_FILE="$w/alerts.log" CADENCE_ALERT_DEDUPE_DIR="$w/sent" CADENCE_ALERT_SEND_CMD="$w/stub/notify"

bash "$cad" run --repo "$w" >"$w/run0.out" 2>&1 || fail "a clean pass exited non-zero"
grep -q -- "--ingest-now" "$w/observe.args" || fail "observe was not asked to ingest"
grep -q -- "--read-ok 1" "$w/observe.args" || fail "observe was not told the PR read worked"
grep -q -- "--doc" "$w/observe.args" && fail "a chief document was fed without being named"
grep -q "^7	feat/x	" "$w/observe.stdin" || fail "the PR rows did not reach observe"
[ "$(wc -l < "$w/hold.calls")" = 1 ] || fail "expired holds were not released"
echo "1. clean pass: observe got --ingest-now, --read-ok 1, the PR rows and no --doc"

STUB_OBSERVE_RC=3 bash "$cad" run --repo "$w" >"$w/run1.out" 2>&1 && fail "a failed feed exited 0"
[ "$(wc -l < "$w/hold.calls")" = 2 ] || fail "a failed feed stopped the hold release"
echo "2. failed feed: exit non-zero, holds still released"

bash "$cad" arm >/dev/null 2>&1 || fail "arm failed"
[ "$(grep -c "# HIMMEL-StateFeed" "$w/tab")" = 1 ] || fail "arm did not install exactly one entry"
grep -q '^\*/5 \* \* \* \* ' "$w/tab" || fail "the entry is not every 5 minutes"
bash "$cad" disarm >/dev/null 2>&1 || fail "disarm failed"
grep -q "# HIMMEL-StateFeed" "$w/tab" && fail "disarm left the entry"
echo "3. arm installed */5, disarm removed it"

scan="$PWD/scripts/handover/chief-kit/orphan-scan.sh"
printf '#!/usr/bin/env bash\ncat "%s/threads.json"\n' "$w" > "$w/stub/thread-list"
printf '#!/usr/bin/env bash\nprintf %%s %s\n' "'[{\"number\":7,\"headRefName\":\"feat/abc-1-x\",\"author\":{\"login\":\"a\"}},{\"number\":8,\"headRefName\":\"feat/abc-2-x\",\"author\":{\"login\":\"a\"}}]'" > "$w/stub/pr-gh"
printf '{"threads":[{"threadId":"mine","title":"ABC-1","state":"running","parentThreadId":"chief"},{"threadId":"stray","title":"x","state":"running","parentThreadId":"root"},{"threadId":"root","title":"y","state":"running","parentThreadId":null}]}\n' > "$w/threads.json"
chmod +x "$w/stub/thread-list" "$w/stub/pr-gh"
got="$(ORPHAN_SCAN_THREAD_LIST="$w/stub/thread-list" ORPHAN_SCAN_GH="$w/stub/pr-gh" bash "$scan" --t3 --chief chief --repo "$w" 2>&1)" || fail "the T3 orphan scan exited non-zero"
[ "$got" = "# orphan thread stray its parent chain reaches no given chief
# orphan pr 8 no unsettled thread holds ABC-2" ] || fail "the T3 orphan scan did not name exactly the stray thread and the unheld PR"
echo "4. orphan scan --t3: named the stray thread and the unheld PR, nothing else"

echo "EVIDENCE-CLAIM holds"
exit 0
