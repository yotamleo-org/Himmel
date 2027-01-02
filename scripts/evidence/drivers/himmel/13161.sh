#!/usr/bin/env bash
# evidence: one state-feed pass reads the open PRs into observe.sh with --ingest-now and no chief document, releases expired holds even when the feed fails, and exits 1 on a failed feed; arm installs one every-5-minutes crontab entry and disarm removes it; the station checks send a red main and a long-running machine once each to the running chief, say when it is over, say so when a reading keeps failing, and keep an undelivered finding for the next run; the orphan scan names a T3 thread and a pull request that nobody holds.
# verify: feature
# mutate: scripts/state/station-checks.sh::! deliver "This is over
# not-shown: the live state database, GitHub, the real crontab and the station systemd timer; stand-in commands answer, see https://github.com/yotamleo-org/Himmel
# shellcheck disable=SC2016
set -u
export HIMMEL_SECRETS_KEYRING=off

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
# shellcheck source=/dev/null
. scripts/lib/git-clean.sh && git_env_scrub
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

mkdir -p "$w/scripts/state" && echo 'echo yes' > "$w/scripts/state/state-feed-cadence.sh"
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

checks="$PWD/scripts/state/station-checks.sh"
[ -f "$checks" ] || fail "no station-checks.sh"
printf '[ "${STUB_ALERT_RC:-0}" = 0 ] || exit 1\ntext="$(cat)"\nprintf "%%s\\n" "${text#Station check: }" >>"%s/delivered"\n' "$w" > "$w/stub/send"
{ git -C "$w" init -q && git -C "$w" remote add origin https://github.com/o/r.git; } || fail "no scratch repository"
printf '{"chiefs":{"c":{"nwo":"o/r","mode":"t3","state":"active","primary":true,"threadId":"t"}}}\n' > "$w/chiefs.json"
printf '#!/usr/bin/env bash\nprintf "900\\tabcdef1234567\\tfailure\\tbroken\\n"\n' > "$w/stub/runs"
printf '#!/usr/bin/env bash\necho "STALL-SUMMARY stuck=0 queue=0"\n' > "$w/stub/stall"
printf '#!/usr/bin/env bash\nexit 1\n' > "$w/stub/vmlease"
printf '#!/usr/bin/env bash\ncase "$*" in *--project=example-project*) echo %s ;; *) echo "[]" ;; esac\n' \
    "'[{\"name\":\"worker-1\",\"zone\":\"z/us-central1-a\",\"lastStartTimestamp\":\"2020-01-01T00:00:00Z\"}]'" > "$w/stub/gcloud"
printf '#!/usr/bin/env bash\necho "nothing new"\n' > "$w/stub/postmortem"
printf '#!/usr/bin/env bash\n' > "$w/stub/systemctl"
chmod +x "$w"/stub/*
: > "$w/delivered"
export STATION_CHECK_STATE_DIR="$w/checks" STATION_CHECK_GH="$w/stub/runs" STATION_CHECK_STALL="$w/stub/stall" STATION_CHECK_VMLEASE="$w/stub/vmlease" STATION_CHECK_SYSTEMCTL="$w/stub/systemctl" \
    STATION_CHECK_POSTMORTEM="$w/stub/postmortem" STATION_CHECK_SEND="$w/stub/send" STATION_CHECK_CHIEFS="$w/chiefs.json" GCLOUD="$w/stub/gcloud" GCP_WORKER_PROJECT="example-project" GCP_RUNNERS_PROJECT="example-runners"

STUB_ALERT_RC=1 bash "$checks" run --repo "$w" >"$w/c0.out" 2>&1 || fail "the checks exited non-zero"
[ ! -s "$w/delivered" ] || fail "a failed delivery was counted as sent"
bash "$checks" run --repo "$w" >"$w/c1.out" 2>&1 || fail "the checks exited non-zero"
[ "$(grep -c "^Main is red" "$w/delivered")" = 1 ] || fail "the red main run was not reported once"
[ "$(grep -c "Google machine worker-1 " "$w/delivered")" = 1 ] || fail "the long-running machine was not reported once"
echo "4. red main and a long-running machine: kept when delivery failed, reported once when it worked"
bash "$checks" run --repo "$w" >"$w/c2.out" 2>&1 || fail "the checks exited non-zero"
[ "$(grep -c "VirtualBox machine check could not be read" "$w/delivered")" = 1 ] || fail "three failed VirtualBox readings were not reported"
[ "$(wc -l < "$w/delivered")" = 3 ] || fail "a finding was repeated"
echo "5. third failed VirtualBox reading is a finding; nothing repeated"
printf '#!/usr/bin/env bash\nprintf "901\\tbbbb\\tsuccess\\tfixed\\n"\n' > "$w/stub/runs"
bash "$checks" run --repo "$w" >"$w/c3.out" 2>&1 || fail "the checks exited non-zero"
bash "$checks" run --repo "$w" >"$w/c4.out" 2>&1 || fail "the checks exited non-zero"
[ "$(grep -c "^This is over, the check no longer finds it: Main is red" "$w/delivered")" = 1 ] || fail "the end of the red main was not said once"
echo "6. main green again: the chief is told once that it is over"

scan="$PWD/scripts/handover/chief-kit/orphan-scan.sh"
printf '#!/usr/bin/env bash\ncat "%s/threads.json"\n' "$w" > "$w/stub/thread-list"
printf '#!/usr/bin/env bash\nprintf %%s %s\n' "'[{\"number\":7,\"headRefName\":\"feat/abc-1-x\",\"author\":{\"login\":\"a\"}},{\"number\":8,\"headRefName\":\"feat/abc-2-x\",\"author\":{\"login\":\"a\"}}]'" > "$w/stub/pr-gh"
printf '{"threads":[{"threadId":"mine","title":"ABC-1","state":"running","parentThreadId":"chief"},{"threadId":"stray","title":"x","state":"running","parentThreadId":"root"},{"threadId":"root","title":"y","state":"running","parentThreadId":null}]}\n' > "$w/threads.json"
chmod +x "$w/stub/thread-list" "$w/stub/pr-gh"
got="$(ORPHAN_SCAN_THREAD_LIST="$w/stub/thread-list" ORPHAN_SCAN_GH="$w/stub/pr-gh" bash "$scan" --t3 --chief chief --repo "$w" 2>&1)" || fail "the T3 orphan scan exited non-zero"
[ "$got" = "# orphan thread stray its parent chain reaches no given chief
# orphan pr 8 no unsettled thread holds ABC-2" ] || fail "the T3 orphan scan did not name exactly the stray thread and the unheld PR"
echo "7. orphan scan --t3: named the stray thread and the unheld PR, nothing else"

echo "EVIDENCE-CLAIM holds"
exit 0
