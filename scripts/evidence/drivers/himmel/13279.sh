#!/usr/bin/env bash
# verify: feature
# evidence: Each config watcher pass counts in one row per day with its first and last run, failures and alerts, so a quiet week and a stopped watcher no longer look the same; the week command names each gap of more than ten minutes, a real loss still alerts, and no setting's value is recorded. https://github.com/yotamleo-org/Himmel
# not-shown: seven full days of passes on the operator's station, which need the merged watcher to run for a week
# mutate: scripts/lib/config-audit.sh::finally { recordPass(); }
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/lib/config-audit.sh ] || fail "no config audit at this ref"

tmp="$(mktemp -d "${TMPDIR:?}/ev-watch-days.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'find "$tmp" -delete 2>/dev/null' EXIT
station="$tmp/station"
mkdir -p "$tmp/user" "$station" "$tmp/clone"
canary="ev-value-13279"
: > "$tmp/alerts"
printf '#!/usr/bin/env bash\nprintf "alert\\n" >> "%s"\n' "$tmp/alerts" > "$tmp/alert-cmd"
chmod +x "$tmp/alert-cmd"
printf '{"policy":{"HIMMEL_FLEET_CAP":"%s"}}\n' "$canary" > "$station/config.json"
printf 'PLAIN_SETTING=1\n' > "$tmp/clone/env-fixture"

ca() {
    local at="$1"; shift
    env -u HIMMEL_CONFIG_AUDIT_DIR HOME="$tmp/user" HIMMEL_CONFIG_DIR="$station" \
        HIMMEL_CONFIG_AUDIT_ENV_FILE="$tmp/clone/env-fixture" HIMMELCTL_CACHE_DIR="$tmp/no-cache" \
        HIMMEL_CONFIG_ALERT_CMD="$tmp/alert-cmd" HIMMEL_CONFIG_AUDIT_REREAD_MS=0 \
        HIMMEL_CONFIG_AUDIT_NOW="$at" HIMMEL_TEST_FIXTURE=1 bash scripts/lib/config-audit.sh "$@" 2>/dev/null
}
days="$station/state/config-audit/watch-days.jsonl"

echo "1. two quiet passes, one after a long stop"
ca 2026-03-01T12:00:00Z watch || fail "a quiet pass did not succeed"
ca 2026-03-01T13:00:00Z watch || fail "the second quiet pass did not succeed"
[ -f "$days" ] || fail "a quiet pass left no record"
grep -q '"runs":2' "$days" || fail "the passes were not counted"

echo "2. a real loss still alerts and is counted"
printf '{"version":1}\n' > "$station/config.json"
ca 2026-03-01T13:01:00Z watch || fail "the pass with a loss did not succeed"
[ -s "$tmp/alerts" ] || fail "a removed key raised no alert"
grep -q '"alerts":1' "$days" || fail "the alert was not counted"
grep -qF "$canary" "$days"
case $? in 1) ;; 0) fail "a value reached the record" ;; *) fail "cannot read the day record" ;; esac

echo "3. the printed week names the gaps"
out="$(ca 2026-03-01T13:02:00Z week)" || fail "week did not succeed"
case "$out" in *"gap 2026-03-01T12:00:00Z to 2026-03-01T13:00:00Z (60 min)"*) ;; *) fail "the gap is not named" ;; esac
echo "EVIDENCE-CLAIM holds"
