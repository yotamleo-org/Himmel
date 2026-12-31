#!/usr/bin/env bash
# scripts/lib/test-config-audit.sh — fixture test for scripts/lib/config-audit.sh
# and its writers.
# Platform: bash 3.2+, needs node.
set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
CA="$HERE/config-audit.sh"
PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); echo "PASS $1"; }
fail() { FAIL=$((FAIL + 1)); echo "FAIL $1"; }
has()  { case "$3" in *"$2"*) pass "$1" ;; *) fail "$1 — missing '$2'" ;; esac; }
lacks() { case "$3" in *"$2"*) fail "$1 — found '$2'" ;; *) pass "$1" ;; esac; }
eq()   { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (want '$2', got '$3')"; fi; }

command -v node >/dev/null 2>&1 || { echo "SKIP: node not installed"; exit 0; }

REAL_STATE="${HOME:-/nonexistent}/.himmel/state/config-audit"
real_marks() { ls "$REAL_STATE/backups" 2>&1; wc -l < "$REAL_STATE/audit.jsonl" 2>/dev/null; }
real_before=$(real_marks)

TMP=$(mktemp -d "${TMPDIR:-/tmp}/test-config-audit.XXXXXX") || exit 1
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home"
export HIMMEL_CONFIG_DIR="$HOME/.himmel"
export HIMMEL_CONFIG_AUDIT_ENV_FILE="$TMP/clone/.env"
export HIMMEL_POLICY_FOLLOWS_HOME=1
export HIMMELCTL_CACHE_DIR="$TMP/no-cache"
export HIMMEL_TEST_FIXTURE=1
unset HIMMEL_CONFIG_AUDIT_DIR BRIDGE_ROOT HIMMEL_CONFIG_BACKUPS_KEEP CLAUDECODE
export HIMMEL_CONFIG_AUDIT_REREAD_MS=0
STATE="$HIMMEL_CONFIG_DIR/state/config-audit"
mkdir -p "$HIMMEL_CONFIG_DIR" "$TMP/clone" "$HOME/.claude"

ALERTS="$TMP/alerts.log"; : > "$ALERTS"
# shellcheck disable=SC2016 # $1 belongs to the generated stub
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$1" >> "%s"\n' "$ALERTS" > "$TMP/alert-cmd"
chmod +x "$TMP/alert-cmd"
export HIMMEL_CONFIG_ALERT_CMD="$TMP/alert-cmd"

CANARY="CANARY-$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n')"
printf '{"version":1,"policy":{"HIMMEL_FLEET_CAP":"40","CR_REQUIRE_CROSS_MODEL":"%s"}}\n' "$CANARY" > "$HIMMEL_CONFIG_DIR/config.json"
printf 'HANDOVER_DIR=%s\nHIMMEL_INITIATIVE=execute\n' "$TMP/handovers-$CANARY" > "$HIMMEL_CONFIG_DIR/himmel.conf"
printf 'JIRA_API_TOKEN=%s\n' "$CANARY" > "$TMP/clone/.env"

id=$(bash "$CA" pre "$HIMMEL_CONFIG_DIR/config.json" --script test)
case "$id" in [0-9]*T[0-9]*Z-*) pass "1 pre prints a backup id" ;; *) fail "1 pre printed '$id'" ;; esac
for f in .env himmel.conf config.json manifest.json; do
    if [ -f "$STATE/backups/$id/$f" ]; then pass "1 the backup holds $f"; else fail "1 the backup lacks $f"; fi
done
if cmp -s "$TMP/clone/.env" "$STATE/backups/$id/.env"; then pass "1 the backup .env matches the live .env"; else fail "1 the backup .env differs from the live .env"; fi
if cmp -s "$HIMMEL_CONFIG_DIR/config.json" "$STATE/backups/$id/config.json"; then pass "1 the backup config.json matches the live file"; else fail "1 the backup config.json differs from the live file"; fi
eq "1 a backup file is mode 600" 600 "$(stat -c %a "$STATE/backups/$id/.env" 2>/dev/null || stat -f %Lp "$STATE/backups/$id/.env")"
printf '{"version":1,"policy":{"HIMMEL_FLEET_CAP":"40","ARMAUTOMERGE":"%s"}}\n' "$CANARY" > "$HIMMEL_CONFIG_DIR/config.json"
bash "$CA" post "$id" "$HIMMEL_CONFIG_DIR/config.json" write --script test >/dev/null
row=$(tail -n 1 "$STATE/audit.jsonl" 2>/dev/null)
has "1 the row names the added key" '"keys_added":["policy.ARMAUTOMERGE"]' "$row"
has "1 the row names the removed key" '"keys_removed":["policy.CR_REQUIRE_CROSS_MODEL"]' "$row"
has "1 the row names its script" '"script":"test"' "$row"
has "1 the row names its backup" "\"backup\":\"$id\"" "$row"
lacks "1 no value reaches the audit log" "$CANARY" "$(cat "$STATE/audit.jsonl" 2>/dev/null)"
id2=$(bash "$CA" pre "$HIMMEL_CONFIG_DIR/config.json" --script test)
id3=$(bash "$CA" pre "$HIMMEL_CONFIG_DIR/config.json" --script test)
eq "1 an unchanged set reuses its newest backup" "$id2" "$id3"

for i in 1 2 3 4 5; do
    b=$(HIMMEL_CONFIG_BACKUPS_KEEP=3 bash "$CA" pre "$HIMMEL_CONFIG_DIR/config.json" --script test)
    printf '{"version":1,"policy":{"HIMMEL_FLEET_CAP":"%s"}}\n' "$i" > "$HIMMEL_CONFIG_DIR/config.json"
    HIMMEL_CONFIG_BACKUPS_KEEP=3 bash "$CA" post "$b" "$HIMMEL_CONFIG_DIR/config.json" write --script test >/dev/null
done
eq "2 KEEP=3 keeps three backups" 3 "$(find "$STATE/backups" -mindepth 1 -maxdepth 1 -type d | wc -l | tr -d ' ')"

bash "$CA" watch 2>/dev/null
bash "$CA" watch 2>/dev/null
eq "3 RED control: an unchanged set raises no alert" 0 "$(wc -l < "$ALERTS" | tr -d ' ')"
rm -f "$HIMMEL_CONFIG_DIR/config.json"
bash "$CA" watch 2>/dev/null
alert=$(cat "$ALERTS")
has "3 a deleted config.json alerts" "config.json deleted" "$alert"
has "3 the alert names a lost key" "policy.HIMMEL_FLEET_CAP" "$alert"
has "3 the alert names the newest good backup" "newest good backup 2" "$alert"
lacks "3 no value reaches the alert" "$CANARY" "$alert"
bash "$CA" watch 2>/dev/null
eq "3 the same loss alerts once" 1 "$(wc -l < "$ALERTS" | tr -d ' ')"
out=$(bash "$CA" check); rc=$?
eq "3 check exits 3 on a loss" 3 "$rc"
has "3 check names the file" "LOSS	config.json	deleted" "$out"
sed -i.bak '/^HIMMEL_INITIATIVE=/d' "$HIMMEL_CONFIG_DIR/himmel.conf" && rm -f "$HIMMEL_CONFIG_DIR/himmel.conf.bak"
bash "$CA" watch 2>/dev/null
has "3 a lost himmel.conf key alerts" "lost keys: HIMMEL_INITIATIVE" "$(tail -n 1 "$ALERTS")"

good=$(bash "$CA" check | awk -F'\t' '$1 == "LOSS" && $2 == "config.json" { print $5 }')
lst=$(bash "$CA" list)
has "4 list names the good backup" "$good" "$lst"
has "4 list says config.json comes back" "config.json back" "$lst"
lacks "4 list prints no value" "$CANARY" "$lst"
out=$(bash "$CA" restore "$good" --script test-restore)
has "4 restore reports the id" "result=restored id=$good" "$out"
has "4 config.json is back with its key" '"HIMMEL_FLEET_CAP"' "$(cat "$HIMMEL_CONFIG_DIR/config.json" 2>/dev/null)"
has "4 the restore leaves an audit row" '"action":"restore"' "$(tail -n 2 "$STATE/audit.jsonl")"
out=$(bash "$CA" restore 19990101T000000Z-dead); rc=$?
eq "4 an unknown id is refused" 1 "$rc"
bash "$CA" accept >/dev/null
out=$(bash "$CA" check); rc=$?
eq "4 accept clears the loss" 0 "$rc"
cid=$(bash "$CA" pre "$HIMMEL_CONFIG_DIR/config.json" --script test)
conf_before=$(cat "$HIMMEL_CONFIG_DIR/himmel.conf")
printf 'HIMMEL_INITIATIVE=changed\n' >> "$HIMMEL_CONFIG_DIR/himmel.conf"
conf_live=$(cat "$HIMMEL_CONFIG_DIR/himmel.conf")
printf '{"tampered":1}\n' > "$STATE/backups/$cid/config.json"
printf '{"version":1,"changed":1}\n' > "$HIMMEL_CONFIG_DIR/config.json"
out=$(bash "$CA" restore "$cid"); rc=$?
eq "4 a corrupt backup is refused" 1 "$rc"
has "4 the refusal names the corrupt file" "result=corrupt id=$cid file=config.json" "$out"
eq "4 a refused restore writes no file" "$conf_live" "$(cat "$HIMMEL_CONFIG_DIR/himmel.conf")"
[ "$conf_before" != "$conf_live" ] || fail "4 RED control: himmel.conf differs from its backup"
if [ "$(id -u)" != 0 ]; then
    printf 'HIMMEL_INITIATIVE=changed-again\n' >> "$HIMMEL_CONFIG_DIR/himmel.conf"
    cfg_live=$(cat "$HIMMEL_CONFIG_DIR/config.json")
    chmod 555 "$STATE/backups"
    out=$(bash "$CA" restore "$good" 2>&1); rc=$?
    chmod 755 "$STATE/backups"
    eq "4 a restore with no undo backup is refused" 1 "$rc"
    has "4 the refusal says why" "result=no-undo-backup" "$out"
    eq "4 a restore with no undo backup writes no file" "$cfg_live" "$(cat "$HIMMEL_CONFIG_DIR/config.json")"
fi
for sfx in ffff 0000; do
    mkdir -p "$STATE/backups/20991231T000000Z-$sfx"
    printf '{"ts":"2099-12-31T00:00:00Z","script":"order-%s","ms":%s,"target":"%s","files":{}}\n' \
        "$sfx" "$([ "$sfx" = ffff ] && echo 4102444800000 || echo 4102444800001)" "$TMP/order" > "$STATE/backups/20991231T000000Z-$sfx/manifest.json"
done
eq "4 the later backup of one second lists first" "20991231T000000Z-0000" "$(bash "$CA" list | head -n 1 | cut -d' ' -f1)" # tail-pipe-ok: list output, not a gate
rm -rf "$STATE/backups/20991231T000000Z-ffff" "$STATE/backups/20991231T000000Z-0000"
saved_env=$(cat "$TMP/clone/.env")
: > "$TMP/clone/.env"
bash "$CA" accept >/dev/null
out=$(bash "$CA" check); rc=$?
eq "4 an unchanged empty .env is healthy" 0 "$rc"
rm -f "$TMP/clone/.env"
out=$(bash "$CA" check)
eq "4 an empty lost-key list prints -" "-" "$(printf '%s\n' "$out" | awk -F'\t' '$1 == "LOSS" && $2 == ".env" { print $4 }')"
printf '%s\n' "$saved_env" > "$TMP/clone/.env"
bash "$CA" accept >/dev/null
conf_saved=$(cat "$HIMMEL_CONFIG_DIR/himmel.conf")
printf 'HANDOVER_DIR=%s\nHIMMEL_INITIATIVE=execute\n' "$TMP/h" > "$HIMMEL_CONFIG_DIR/himmel.conf"
printf '%s\nHIMMEL_INITIATIVE=off\n' "$saved_env" > "$TMP/clone/.env"
lid=$(bash "$CA" pre "$HIMMEL_CONFIG_DIR/config.json" --script test)
printf '%s\n' "$saved_env" > "$TMP/clone/.env"
out=$(bash "$CA" restore "$lid" --script test-restore 2>&1)
has "4 a legacy key the live himmel.conf sets is named as a conflict" "himmel.conf still sets HIMMEL_INITIATIVE" "$out"
lacks "4 a conflicting key is not said to still work" "they still work" "$out"
printf '%s\n' "$conf_saved" > "$HIMMEL_CONFIG_DIR/himmel.conf"
printf '%s\n' "$saved_env" > "$TMP/clone/.env"
bash "$CA" accept >/dev/null
pol_saved=$(cat "$HIMMEL_CONFIG_DIR/config.json")
printf '{"policy":{"CR_REQUIRE_CROSS_MODEL":"1"}}\n' > "$HIMMEL_CONFIG_DIR/config.json"
printf '%s\nCR_REQUIRE_CROSS_MODEL=0\n' "$saved_env" > "$TMP/clone/.env"
polid=$(bash "$CA" pre "$HIMMEL_CONFIG_DIR/config.json" --script test)
printf '%s\n' "$saved_env" > "$TMP/clone/.env"
out=$(bash "$CA" restore "$polid" --script test-restore 2>&1)
has "4 a legacy policy key the live config.json sets is named as a conflict" "config.json still sets CR_REQUIRE_CROSS_MODEL" "$out"
lacks "4 a policy key config.json sets is not said to still work" "they still work" "$out"
printf '%s\n' "$pol_saved" > "$HIMMEL_CONFIG_DIR/config.json"
printf '%s\n' "$saved_env" > "$TMP/clone/.env"
bash "$CA" accept >/dev/null
printf '{"policy":\n' > "$HIMMEL_CONFIG_DIR/config.json"
printf '%s\nCR_REQUIRE_CROSS_MODEL=0\n' "$saved_env" > "$TMP/clone/.env"
badid=$(bash "$CA" pre "$HIMMEL_CONFIG_DIR/config.json" --script test)
printf '%s\n' "$saved_env" > "$TMP/clone/.env"
out=$(bash "$CA" restore "$badid" --script test-restore 2>&1)
has "4 an unreadable config.json is named" "config.json cannot be read" "$out"
lacks "4 a policy key beside an unreadable config.json is not said to still work" "they still work" "$out"
printf '%s\n' "$pol_saved" > "$HIMMEL_CONFIG_DIR/config.json"
printf '%s\n' "$saved_env" > "$TMP/clone/.env"
bash "$CA" accept >/dev/null

before=$(wc -l < "$STATE/audit.jsonl")
HIMMEL_LUNA_CONFIG_PATH="$HIMMEL_CONFIG_DIR/config.json" node -e '
    const lc = require(process.argv[1]);
    const d = lc.load(); d.luna.cadence.enabled = true; lc.save(d);' "$REPO/scripts/himmelctl/lib/luna-config.js" 2>"$TMP/lc.err"
row=$(tail -n 1 "$STATE/audit.jsonl")
eq "5 luna-config save adds one row" $((before + 1)) "$(wc -l < "$STATE/audit.jsonl" | tr -d ' ')"
has "5 the row names luna-config" '"script":"himmelctl luna-config"' "$row"
has "5 the row names the changed key" 'luna.cadence.enabled' "$row"

before=$(wc -l < "$STATE/audit.jsonl")
URL="https://$(printf '%s' "$CANARY" | tr '[:upper:]' '[:lower:]').atlassian.net"
SS_URL="$URL" node -e '
    const ss = require(process.argv[1]);
    const ctx = { home: process.env.HOME, himmelRoot: process.argv[2], projectRoot: process.argv[2], env: { HIMMEL_CONFIG_DIR: process.env.HIMMEL_CONFIG_DIR } };
    ss.write("JIRA_BASE_URL", process.env.SS_URL, ctx);' "$REPO/scripts/himmelctl/lib/secret-store.js" "$TMP/clone" 2>"$TMP/ss.err"
row=$(tail -n 1 "$STATE/audit.jsonl")
eq "6 the secret-store write adds one row" $((before + 1)) "$(wc -l < "$STATE/audit.jsonl" | tr -d ' ')"
has "6 the row names JIRA_BASE_URL" '"keys_added":["JIRA_BASE_URL"]' "$row"
lacks "6 the row holds no value" "$(printf '%s' "$CANARY" | tr '[:upper:]' '[:lower:]')" "$row"

FX="$TMP/fx"
mkdir -p "$FX/scripts/setup" "$FX/scripts/lib" "$FX/scripts/himmelctl/lib" "$FX/docs/setup"
cp "$REPO/scripts/setup/migrate-env.sh" "$REPO/scripts/setup/migrate-env-config.sh" "$FX/scripts/setup/"
cp "$HERE/load-dotenv.sh" "$HERE/prim.sh" "$HERE/chokepoint-seam-guard.sh" "$CA" "$FX/scripts/lib/"
cp "$HERE/himmel-secrets" "$FX/scripts/lib/"
cp "$REPO/scripts/himmelctl/lib/config-keys.json" "$REPO/scripts/himmelctl/lib/secrets-manifest.json" "$FX/scripts/himmelctl/lib/"
cp "$REPO/docs/setup/himmel-config.example.json" "$FX/docs/setup/"
printf 'JIRA_PROJECT_KEY=\n' > "$FX/.env.example"
printf '{"version":1,"policy":{"ENV_MIGRATION_CONSENT":"1"}}\n' > "$HIMMEL_CONFIG_DIR/config.json"
printf 'JIRA_PROJECT_KEY=ZQX-%s\n' "$CANARY" > "$FX/.env"
before=$(wc -l < "$STATE/audit.jsonl")
HIMMEL_CONFIG_AUDIT_ENV_FILE="$FX/.env" bash "$FX/scripts/setup/migrate-env.sh" --env "$FX/.env" </dev/null >"$TMP/me.out" 2>&1
rows=$(tail -n +$((before + 1)) "$STATE/audit.jsonl")
has "7 migrate-env leaves a row" '"script":"migrate-env.sh"' "$rows"
has "7 the row names the moved key" 'JIRA_PROJECT_KEY' "$rows"
lacks "7 no value reaches the rows" "$CANARY" "$rows"

nb=$(find "$STATE/backups" -mindepth 1 -maxdepth 1 -type d | wc -l | tr -d ' ')
mkdir -p "$TMP/elsewhere"; printf 'A=1\n' > "$TMP/elsewhere/himmel.conf"
out=$(bash "$CA" pre "$TMP/elsewhere/himmel.conf" --script test)
eq "8 an out-of-scope pre prints no id" "" "$out"
eq "8 an out-of-scope pre takes no backup" "$nb" "$(find "$STATE/backups" -mindepth 1 -maxdepth 1 -type d | wc -l | tr -d ' ')"
printf '{}\n' > "$HOME/.claude/settings.json"
out=$(bash "$CA" pre "$HOME/.claude/settings.json" --script test)
has "8 a ~/.claude settings file is in scope" "$STATE/backups/$out/extra/settings.json" "$(ls "$STATE/backups/$out/extra/settings.json" 2>&1)"
printf 'JIRA_API_TOKEN=%s\nexport OTHER_TOKEN=%s\nKEEP_A=1\nONLY_COPY=%s\n' "$CANARY-j" "$CANARY-o" "$CANARY-c" > "$TMP/clone/.env"
sid=$(bash "$CA" pre "$HIMMEL_CONFIG_DIR/config.json" --script test)
out=$(bash "$CA" scrub --dry-run " JIRA_API_TOKEN OTHER_TOKEN " " JIRA_API_TOKEN OTHER_TOKEN ONLY_COPY ")
has "9 a dry run names the backup it would scrub" "would-scrub $sid" "$out"
has "9 a dry run changes nothing" "JIRA_API_TOKEN=" "$(cat "$STATE/backups/$sid/.env")"
out=$(bash "$CA" scrub " JIRA_API_TOKEN OTHER_TOKEN " " JIRA_API_TOKEN OTHER_TOKEN ONLY_COPY ")
has "9 the scrub names the backup it changed" "scrubbed $sid" "$out"
has "9 the scrub names a line with no other copy" "kept $sid ONLY_COPY" "$out"
lacks "9 the scrub prints no value" "$CANARY" "$out"
bk=$(cat "$STATE/backups/$sid/.env")
lacks "9 the plain secret line left the backup" "JIRA_API_TOKEN" "$bk"
lacks "9 the exported secret line left the backup" "OTHER_TOKEN" "$bk"
has "9 a line outside the set stays" "KEEP_A=1" "$bk"
has "9 a line with no other copy stays" "ONLY_COPY=" "$bk"
eq "9 the scrubbed backup is mode 600" 600 "$(stat -c %a "$STATE/backups/$sid/.env" 2>/dev/null || stat -f %Lp "$STATE/backups/$sid/.env")"
mfok=$(node -e 'const fs=require("fs"),c=require("crypto"),d=process.argv[1];
    const m=JSON.parse(fs.readFileSync(d+"/manifest.json","utf8")), h=(b)=>c.createHash("sha256").update(b).digest("hex");
    const ok=m.files[".env"].sha256===h(fs.readFileSync(d+"/.env")) && m.digest===h(Buffer.from(JSON.stringify(Object.keys(m.files).map((n)=>[n,m.files[n].sha256]))));
    process.stdout.write(ok?"true":"false")' "$STATE/backups/$sid")
eq "9 the manifest sha256 and digest match the scrubbed file" true "$mfok"
out=$(bash "$CA" restore "$sid" --yes --script test-restore)
has "9 a scrubbed backup still restores" "result=restored id=$sid" "$out"
out=$(bash "$CA" scrub " JIRA_API_TOKEN OTHER_TOKEN " " JIRA_API_TOKEN OTHER_TOKEN ONLY_COPY ")
lacks "9 a second scrub changes nothing" "scrubbed $sid" "$out"

S10="$TMP/s10"
S10_STATE="$S10/.himmel/state/config-audit"
st() { HIMMEL_CONFIG_DIR="$S10/.himmel" HIMMEL_CONFIG_AUDIT_ENV_FILE="$S10/clone/.env" bash "$CA" "$@"; }
new_station() { rm -rf "$S10"; mkdir -p "$S10/.himmel" "$S10/clone"; : > "$ALERTS"; }
nbk() { local d n=0; for d in "$S10_STATE"/backups/*/; do [ -d "$d" ] && n=$((n + 1)); done; echo "$n"; }
mode_of() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; } # gnu-ok: the BSD form follows on the same line
holds() { grep -q -- "$2" "$1" 2>/dev/null; }
V1="$CANARY-v1"; V2="$CANARY-v2"
put_station() {
    printf '{"version":1,"policy":{"HIMMEL_FLEET_CAP":"%s"}}\n' "$1" > "$S10/.himmel/config.json"
    printf 'HANDOVER_DIR=%s\nHIMMEL_INITIATIVE=execute\n' "$1" > "$S10/.himmel/himmel.conf"
    printf 'JIRA_PROJECT_KEY=HIMMEL\n' > "$S10/clone/.env"
}

new_station; put_station "$V1"
eq "10a control: no watch snapshot yet" absent "$([ -f "$S10_STATE/watch.json" ] && echo present || echo absent)"
st watch 2>/dev/null
n_before=$(nbk)
rm -f "$S10/.himmel/config.json"
st watch 2>/dev/null
bid=$(st check | awk -F'\t' '$1 == "LOSS" && $2 == "config.json" { print $5 }')
case "$bid" in [0-9]*T[0-9]*Z-*) pass "10a the alert path names a backup id" ;; *) fail "10a no backup id named (got '$bid')" ;; esac
if holds "$S10_STATE/backups/$bid/config.json" "$V1"; then pass "10a the named backup holds the config.json value"; else fail "10a the named backup lacks the config.json value"; fi
eq "10a the backup config.json is mode 600" 600 "$(mode_of "$S10_STATE/backups/$bid/config.json")"
has "10a the alert names the backup" "newest good backup $bid" "$(cat "$ALERTS")"
lacks "10a alerts.jsonl does not say backup null" '"backup":null' "$(cat "$S10_STATE/alerts.jsonl" 2>/dev/null)"
has "10a alerts.jsonl carries the backup id" "\"backup\":\"$bid\"" "$(cat "$S10_STATE/alerts.jsonl" 2>/dev/null)"
st watch 2>/dev/null; st watch 2>/dev/null
eq "10a a watch over a deleted file writes no backup" "$n_before" "$(nbk)"
lacks "10a no value reaches the alert" "$V1" "$(cat "$ALERTS")"

out=$(st restore "$bid" --script test-restore)
has "10f restore reports the id" "result=restored id=$bid" "$out"
if holds "$S10/.himmel/config.json" "$V1"; then pass "10f the restored config.json holds the value"; else fail "10f the restored config.json lacks the value"; fi

new_station; put_station "$V1"
st watch 2>/dev/null
rm -f "$S10/.himmel/himmel.conf"
st watch 2>/dev/null
bid=$(st check | awk -F'\t' '$1 == "LOSS" && $2 == "himmel.conf" { print $5 }')
case "$bid" in [0-9]*T[0-9]*Z-*) pass "10b the alert path names a backup id" ;; *) fail "10b no backup id named (got '$bid')" ;; esac
if holds "$S10_STATE/backups/$bid/himmel.conf" "$V1"; then pass "10b the named backup holds the himmel.conf value"; else fail "10b the named backup lacks the himmel.conf value"; fi
eq "10b the backup himmel.conf is mode 600" 600 "$(mode_of "$S10_STATE/backups/$bid/himmel.conf")"
has "10b the alert names the backup" "newest good backup $bid" "$(cat "$ALERTS")"

new_station; put_station "$V1"
st watch 2>/dev/null
put_station "$V2"
st watch 2>/dev/null
rm -f "$S10/.himmel/config.json"
st watch 2>/dev/null
g1=0; g2=0
for d in "$S10_STATE"/backups/*/; do
    holds "$d/config.json" "$V1" && g1=$((g1 + 1))
    holds "$d/config.json" "$V2" && g2=$((g2 + 1))
done
eq "10c the first value's backup is still there" 1 "$g1"
eq "10c the changed value has its own backup" 1 "$g2"

new_station; put_station "$V1"
st watch 2>/dev/null; st watch 2>/dev/null; st watch 2>/dev/null
eq "10d three healthy watches of an unchanged set write one backup" 1 "$(nbk)"
put_station "$V2"
st watch 2>/dev/null
eq "10d a changed value writes a second backup" 2 "$(nbk)"

new_station; put_station "$V1"
st watch 2>/dev/null
eq "10e the first watch backs the set up" 1 "$(nbk)"

new_station; put_station "$V1"
out=$(st check); rc=$?
has "10g a present file with no backup is named" "NOBACKUP	config.json" "$out"
eq "10g a missing backup is not a loss" 0 "$rc"
st watch 2>/dev/null
out=$(st check); rc=$?
lacks "10g no warning once every file has a backup" "NOBACKUP" "$out"
has "10g check names the newest backup" "BACKUP	$(ls "$S10_STATE/backups")	" "$out"
case "$(printf '%s\n' "$out" | awk -F'\t' '$1 == "BACKUP" { print $3 }')" in [0-9]*[smhd]) pass "10g check prints the age" ;; *) fail "10g check prints no age" ;; esac
eq "10g a healthy set still exits 0" 0 "$rc"

new_station; put_station "$V1"
aid=$(st pre "$S10/.himmel/config.json" --script test)
for i in 1 2 3 4; do
    put_station "$V1-$i"
    HIMMEL_CONFIG_BACKUPS_KEEP=2 st watch 2>/dev/null
done
if [ -d "$S10_STATE/backups/$aid" ]; then pass "10h watch churn leaves the audited backup"; else fail "10h watch churn evicted the audited backup"; fi
eq "10h watch backups are kept to KEEP" 3 "$(nbk)"

new_station; put_station "$V1"
printf 'JIRA_API_TOKEN=%s\nKEEP_A=1\n' "$V1" > "$S10/clone/.env"
sid=$(st pre "$S10/.himmel/config.json" --script test)
if holds "$S10_STATE/backups/$sid/.env" "$V1"; then pass "10i control: the audited backup holds the secret line"; else fail "10i control: the audited backup lacks the secret line"; fi
st scrub " JIRA_API_TOKEN " " JIRA_API_TOKEN " >/dev/null
st watch 2>/dev/null; st watch 2>/dev/null
leaks=0; envs=0
for d in "$S10_STATE"/backups/*/; do
    holds "$d/.env" "$V1" && leaks=$((leaks + 1))
    case "$d" in *"/$sid/") ;; *) [ -f "$d/.env" ] && envs=$((envs + 1)) ;; esac
done
eq "10i the scrubbed secret is in no backup after two watch passes" 0 "$leaks"
eq "10i a watch pass copies no .env" 0 "$envs"
eq "10i the watch pass still backed the config files up" 2 "$(nbk)"

new_station; put_station "$V1"
st watch 2>/dev/null
wid=$(ls "$S10_STATE/backups")
aid=$(st pre "$S10/.himmel/config.json" --script test)
if [ -n "$aid" ] && [ "$aid" != "$wid" ]; then pass "10j an audited pre after a watch writes its own backup"; else fail "10j the audited pre returned the watcher backup (aid '$aid', wid '$wid')"; fi
for i in 1 2 3 4; do
    put_station "$V1-$i"
    HIMMEL_CONFIG_BACKUPS_KEEP=2 st watch 2>/dev/null
done
if [ -d "$S10_STATE/backups/$aid" ]; then pass "10j the audited backup survives watch churn"; else fail "10j watch churn evicted the audited backup"; fi

new_station; put_station "$V1"
st watch 2>/dev/null
put_station "$V2"
st watch 2>/dev/null
put_station "$V1"
st watch 2>/dev/null
put_station "$V2"
st watch 2>/dev/null
eq "10j a flapping value writes two backups, not four" 2 "$(nbk)"
newest=$(st check | awk -F'\t' '$1 == "BACKUP" { print $2 }')
if holds "$S10_STATE/backups/$newest/config.json" "$V2"; then pass "10j the newest backup is the current value's"; else fail "10j the newest backup is not the current value's"; fi

newest_id() { st check | awk -F'\t' '$1 == "BACKUP" { print $2 }'; }
new_station; put_station "$V1-A"; st watch 2>/dev/null
id_a=$(newest_id)
if [ -n "$id_a" ]; then pass "10j3 the first watch keeps a backup"; else fail "10j3 the first watch kept no backup"; fi
put_station "$V1-B"; st watch 2>/dev/null
put_station "$V1-A"; st watch 2>/dev/null
eq "10j3 A, B, A: the newest backup is A's" "$id_a" "$(newest_id)"
new_station; put_station "$V1-A"; HIMMEL_CONFIG_BACKUPS_KEEP=3 st watch 2>/dev/null
id_a=$(newest_id)
put_station "$V1-B"; HIMMEL_CONFIG_BACKUPS_KEEP=3 st watch 2>/dev/null
id_b=$(newest_id)
put_station "$V1-C"; HIMMEL_CONFIG_BACKUPS_KEEP=3 st watch 2>/dev/null
put_station "$V1-A"; HIMMEL_CONFIG_BACKUPS_KEEP=3 st watch 2>/dev/null
put_station "$V1-D"; HIMMEL_CONFIG_BACKUPS_KEEP=3 st watch 2>/dev/null
if [ -d "$S10_STATE/backups/$id_a" ]; then pass "10j3 A, B, C, A, D at KEEP=3: A's backup is kept"; else fail "10j3 A, B, C, A, D at KEEP=3: A's backup was evicted"; fi
if [ ! -d "$S10_STATE/backups/$id_b" ]; then pass "10j3 A, B, C, A, D at KEEP=3: B's backup is evicted"; else fail "10j3 A, B, C, A, D at KEEP=3: B's backup stayed"; fi
new_station; put_station "$V1-A"; st watch 2>/dev/null
id_a=$(newest_id)
put_station "$V1-B"; st watch 2>/dev/null
put_station "$V1-A"; st watch 2>/dev/null
rm -f "$S10/.himmel/config.json"
st watch 2>/dev/null
has "10j3 A, B, A, delete: the alert names A's backup" "newest good backup $id_a" "$(cat "$ALERTS")"

new_station; put_station "$V1"
st watch 2>/dev/null
mkdir -p "$S10_STATE/backups/20200101T000000Z-aaaa" "$S10_STATE/backups/20200101T000000Z-bbbb" "$S10_STATE/backups/20200101T000000Z-cccc"
printf 'partial\n' > "$S10_STATE/backups/20200101T000000Z-aaaa/.env"
printf 'not json\n' > "$S10_STATE/backups/20200101T000000Z-cccc/manifest.json"
touch -t 202001010000 "$S10_STATE/backups/20200101T000000Z-aaaa" "$S10_STATE/backups/20200101T000000Z-cccc"
if [ "$(id -u)" != 0 ]; then
    mkdir -p "$S10_STATE/backups/20200101T000000Z-dddd"
    printf '{"ts":"2020-01-01T00:00:00Z","files":{}}\n' > "$S10_STATE/backups/20200101T000000Z-dddd/manifest.json"
    chmod 000 "$S10_STATE/backups/20200101T000000Z-dddd/manifest.json"
    touch -t 202001010000 "$S10_STATE/backups/20200101T000000Z-dddd"
fi
put_station "$V2"
st watch 2>/dev/null
if [ ! -d "$S10_STATE/backups/20200101T000000Z-aaaa" ]; then pass "10k an old dir with no manifest is removed"; else fail "10k an old dir with no manifest stayed"; fi
if [ ! -d "$S10_STATE/backups/20200101T000000Z-cccc" ]; then pass "10k an old dir with a manifest that is not JSON is removed"; else fail "10k an old dir with a manifest that is not JSON stayed"; fi
if [ -d "$S10_STATE/backups/20200101T000000Z-bbbb" ]; then pass "10k a fresh dir with no manifest stays (it may be mid-write)"; else fail "10k a fresh dir with no manifest was removed"; fi
if [ "$(id -u)" != 0 ]; then
    if [ -d "$S10_STATE/backups/20200101T000000Z-dddd" ]; then pass "10k an old dir whose manifest cannot be read stays"; else fail "10k an old dir whose manifest cannot be read was removed"; fi
fi

if [ "$(id -u)" != 0 ]; then
    new_station; put_station "$V1"
    st watch 2>/dev/null
    put_station "$V2"
    chmod 555 "$S10_STATE/backups"
    err=$(st watch 2>&1 >/dev/null); rc=$?
    chmod 755 "$S10_STATE/backups"
    eq "10l a failed backup exits 4" 4 "$rc"
    has "10l a failed backup says so on stderr" "WARN: no healthy backup was kept" "$err"
    eq "10l a failed backup leaves no orphan dir" 1 "$(nbk)"
    st watch 2>/dev/null; rc=$?
    eq "10l control: the next pass, with the dir writable, exits 0" 0 "$rc"
    eq "10l control: and keeps the backup" 2 "$(nbk)"
fi

if [ "$(id -u)" != 0 ] && ( ulimit -f 4 ) 2>/dev/null; then
    new_station; put_station "$V1"
    st watch 2>/dev/null
    big=$(head -c 20000 /dev/zero | tr '\0' x)
    printf '{"version":1,"policy":{"HIMMEL_FLEET_CAP":"%s"}}\n' "$big" > "$S10/.himmel/config.json"
    err=$( ( trap '' XFSZ; ulimit -f 4; st watch ) 2>&1 >/dev/null ); rc=$?
    eq "10l2 a copy that fails after the dir is made exits 4" 4 "$rc"
    has "10l2 and says so on stderr" "WARN: no healthy backup was kept" "$err"
    eq "10l2 and leaves no dir behind" 1 "$(nbk)"
    st watch 2>/dev/null; rc=$?
    eq "10l2 control: without the limit the next pass exits 0" 0 "$rc"
    newest=$(newest_id)
    if cmp -s "$S10/.himmel/config.json" "$S10_STATE/backups/$newest/config.json"; then pass "10l2 control: and the kept copy is whole"; else fail "10l2 control: the kept copy differs from the file"; fi
fi

new_station
printf 'JIRA_PROJECT_KEY=HIMMEL\n' > "$S10/clone/.env"
st watch 2>/dev/null
eq "10m a set with only .env present writes no backup" 0 "$(nbk)"
lacks "10m check prints no BACKUP row for an empty store" "BACKUP	" "$(st check)"
new_station; put_station "$V1"
st watch 2>/dev/null
real_id=$(ls "$S10_STATE/backups")
mkdir -p "$S10_STATE/backups/20991231T000000Z-0000"
printf '{"ts":"2099-12-31T00:00:00Z","script":"x","ms":4102444800000,"target":"%s","files":{}}\n' "$TMP/order" > "$S10_STATE/backups/20991231T000000Z-0000/manifest.json"
eq "10m BACKUP names a backup that holds a file, not an empty manifest" "$real_id" "$(st check | awk -F'\t' '$1 == "BACKUP" { print $2 }')"

new_station; put_station "$V1"
st watch 2>/dev/null
put_station "$V2"
st accept >/dev/null
eq "10n accept backs the accepted set up" 2 "$(nbk)"
new_station; put_station "$V1"
st watch 2>/dev/null
printf '{"version":1}\n' > "$S10/.himmel/config.json"
st watch 2>/dev/null
eq "10n a key-losing config.json takes no backup" 1 "$(nbk)"
has "10n and alerts" "lost keys" "$(cat "$ALERTS")"
new_station; put_station "$V1"
st watch 2>/dev/null
printf '{"policy":' > "$S10/.himmel/config.json"
st watch 2>/dev/null
eq "10n a partial config.json takes no backup" 1 "$(nbk)"
has "10n and alerts" "config.json truncated" "$(cat "$ALERTS")"
new_station; put_station "$V1"
st watch 2>/dev/null
: > "$S10/.himmel/himmel.conf"
st watch 2>/dev/null
eq "10n a truncated himmel.conf takes no backup" 1 "$(nbk)"
has "10n and alerts" "himmel.conf truncated" "$(cat "$ALERTS")"
rm -rf "$S10"

put_env11() { printf 'JIRA_PROJECT_KEY=HIMMEL\n%s\n' "$1" > "$S10/clone/.env"; }
RA="$CANARY-ra"; RB="$CANARY-rb"
new_station; put_station "$V1"
put_env11 "$(printf 'TELEGRAMTESTBOTA=%s\nTELEGRAMTESTBOTB=%s' "$RA" "$RB")"
st watch 2>/dev/null
put_env11 "$(printf 'TELEGRAMTESTABOT=%s\nTELEGRAMTESTBOTB=%s' "$RA" "$RB")"
out=$(st check); rc=$?
eq "11a a renamed key exits 0 from check" 0 "$rc"
has "11a check names the old and the new name" "RENAME	.env	TELEGRAMTESTBOTA	TELEGRAMTESTABOT" "$out"
lacks "11a no LOSS row for a rename" "LOSS" "$out"
lacks "11a no value reaches the check rows" "$CANARY" "$out"
put_env11 "$(printf 'TELEGRAMTESTBOTB=%s' "$RB")"
out=$(st check); rc=$?
eq "11b control: a deleted key exits 3" 3 "$rc"
has "11b control: a deleted key is a LOSS row" "LOSS	.env	lost keys	TELEGRAMTESTBOTA" "$out"
lacks "11b control: a deleted key is not a rename" "RENAME" "$out"
put_env11 "$(printf 'TELEGRAMTESTABOT=%s-changed\nTELEGRAMTESTBOTB=%s' "$RA" "$RB")"
out=$(st check); rc=$?
eq "11c control: a rename with a new value exits 3" 3 "$rc"
has "11c control: and names the lost key" "TELEGRAMTESTBOTA" "$out"
new_station; put_station "$V1"
put_env11 "$(printf 'TELEGRAMTESTBOTA=%s\nTELEGRAMTESTBOTB=%s' "$RA" "$RB")"
st watch 2>/dev/null
put_env11 "$(printf 'TELEGRAMTESTABOT=%s\nTELEGRAMTESTBBOT=%s' "$RA" "$RB")"
err=$(st watch 2>&1 >/dev/null); rc=$?
eq "11d a rename sends no alert" 0 "$(wc -l < "$ALERTS" | tr -d ' ')"
eq "11d a rename exits 0 from watch" 0 "$rc"
has "11d the watch text names a rename" "renamed" "$err"
has "11d the watch text names both renames" "TELEGRAMTESTBOTB to TELEGRAMTESTBBOT" "$err"
lacks "11d the rename text is not the alert wording" "⚠️" "$err"
lacks "11d no value reaches the rename text" "$CANARY" "$err"
out=$(st check); rc=$?
eq "11d the rename is the new baseline: check stays quiet" 0 "$rc"
lacks "11d and prints no RENAME row again" "RENAME" "$out"
err=$(st watch 2>&1 >/dev/null)
lacks "11d and the next watch says nothing" "renamed" "$err"
put_env11 "$(printf 'TELEGRAMTESTABOT=%s' "$RA")"
st watch 2>/dev/null
has "11d control: a real loss keeps the alert wording" "⚠️ himmel station config" "$(cat "$ALERTS")"
has "11d control: and names the lost key" "TELEGRAMTESTBBOT" "$(cat "$ALERTS")"
new_station; put_station "$V1"
put_env11 "$(printf 'TELEGRAMTESTBOTA=%s' "$RA")"
st watch 2>/dev/null
node -e 'const f=process.argv[1],fs=require("fs"),w=JSON.parse(fs.readFileSync(f,"utf8"));for(const n of Object.keys(w))delete w[n].digests;fs.writeFileSync(f,JSON.stringify(w));' "$S10_STATE/watch.json"
put_env11 "$(printf 'TELEGRAMTESTABOT=%s' "$RA")"
out=$(st check); rc=$?
eq "11e control: an older watch.json without digests reads a rename as a loss" 3 "$rc"
rm -rf "$S10"

S12="$TMP/s12"; PRIM="$S12/github/himmel"; WT="$PRIM/.claude/worktrees/fix+w"
BUCKET="$S12/luna/handovers/yotamleo/himmel"
S12_STATE="$S12/.himmel/state/config-audit"
mkdir -p "$S12/.himmel" "$BUCKET"
git -C "$PRIM" init -q 2>/dev/null || git init -q "$PRIM"
git -C "$PRIM" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m init
git -C "$PRIM" worktree add -q "$WT" 2>/dev/null
git -C "$S12/luna" init -q 2>/dev/null || git init -q "$S12/luna"
mkdir -p "$WT/scripts/lib" "$WT/scripts/himmelctl/lib"
cp "$HERE/load-dotenv.sh" "$HERE/prim.sh" "$HERE/canon-path.sh" "$HERE/chokepoint-seam-guard.sh" "$HERE/himmel-secrets" "$HERE/dir-lock.mjs" "$CA" "$WT/scripts/lib/"
cp "$REPO/scripts/himmelctl/lib/config-keys.json" "$REPO/scripts/himmelctl/lib/secrets-manifest.json" "$WT/scripts/himmelctl/lib/"
OTHER="$S12/other"
git init -q "$OTHER"
mkdir -p "$OTHER/scripts"
cp -R "$WT/scripts/lib" "$WT/scripts/himmelctl" "$OTHER/scripts/"
printf '{"version":1,"policy":{"HIMMEL_FLEET_CAP":"40"}}\n' > "$S12/.himmel/config.json"
printf 'JIRA_PROJECT_KEY=HIMMEL\nJIRA_API_TOKEN=%s\nALIBABA_QUOTA_AK=%s\n' "$CANARY" "$CANARY" > "$PRIM/.env"
s12() { ( cd "$BUCKET" && env -u HIMMEL_CONFIG_AUDIT_ENV_FILE -u HIMMEL_REPO HIMMEL_CONFIG_DIR="$S12/.himmel" bash "$WT/scripts/lib/config-audit.sh" "$@" ); }
s12o() { ( cd "$BUCKET" && env -u HIMMEL_CONFIG_AUDIT_ENV_FILE -u HIMMEL_REPO HIMMEL_CONFIG_DIR="$S12/.himmel" bash "$OTHER/scripts/lib/config-audit.sh" "$@" ); }
s12r() { ( cd "$BUCKET" && env -u HIMMEL_CONFIG_AUDIT_ENV_FILE HIMMEL_REPO="$WT" HIMMEL_CONFIG_DIR="$S12/.himmel" bash "$OTHER/scripts/lib/config-audit.sh" "$@" ); }
s12x() { ( cd "$BUCKET" && env -u HIMMEL_REPO HIMMEL_CONFIG_AUDIT_ENV_FILE="$S12/luna/.env" HIMMEL_CONFIG_DIR="$S12/.himmel" bash "$WT/scripts/lib/config-audit.sh" "$@" ); }
s12 watch 2>/dev/null
has "12 control: the baseline holds the checkout's .env keys" "ALIBABA_QUOTA_AK" "$(cat "$S12_STATE/watch.json" 2>/dev/null)"
: > "$ALERTS"

out=$(s12 check); rc=$?
eq "12a check from another repo's directory exits 0" 0 "$rc"
lacks "12a and reports no deleted .env" "deleted" "$out"
s12 watch 2>/dev/null
eq "12a watch from another repo's directory sends no alert" 0 "$(wc -l < "$ALERTS" | tr -d ' ')"
has "12a and keeps the .env keys in the baseline" "ALIBABA_QUOTA_AK" "$(cat "$S12_STATE/watch.json" 2>/dev/null)"

out=$(s12x check); rc=$?
eq "12b another repo's absent .env exits 0" 0 "$rc"
has "12b and reads unknown" "UNKNOWN	.env	no file found	$S12/luna/.env" "$out"
lacks "12b and never deleted" "deleted" "$out"
s12x watch 2>/dev/null
eq "12b watch on another repo's .env sends no alert" 0 "$(wc -l < "$ALERTS" | tr -d ' ')"
has "12b and keeps the recorded .env keys" "ALIBABA_QUOTA_AK" "$(cat "$S12_STATE/watch.json" 2>/dev/null)"
cp "$S12_STATE/watch.json" "$S12/watch.before"
out=$(s12x accept 2>&1); rc=$?
eq "12b accept on another repo's .env exits 1" 1 "$rc"
if cmp -s "$S12/watch.before" "$S12_STATE/watch.json"; then pass "12b and leaves watch.json unchanged"; else fail "12b accept rewrote watch.json"; fi
has "12b the refusal names the HIMMEL_REPO route" "set HIMMEL_REPO" "$out"

mv "$PRIM/.env" "$S12/env.away"
out=$(s12 check); rc=$?
eq "12c a .env gone from the recorded path exits 3" 3 "$rc"
has "12c and is a deleted LOSS" "LOSS	.env	deleted" "$out"
s12 watch 2>/dev/null
eq "12c watch alerts the deletion once" 1 "$(wc -l < "$ALERTS" | tr -d ' ')"
has "12c the alert names the deleted .env" "$PRIM/.env deleted" "$(cat "$ALERTS")"
out=$(s12 accept 2>&1); rc=$?
eq "12c accept at the recorded path takes the removal" 0 "$rc"

mv "$S12/env.away" "$PRIM/.env"
s12 accept >/dev/null
grep -v '^ALIBABA_QUOTA_AK=' "$PRIM/.env" > "$S12/env.cut"
mv "$S12/env.cut" "$PRIM/.env"
out=$(s12 check); rc=$?
eq "12d control: a lost key exits 3" 3 "$rc"
has "12d control: and names it" "LOSS	.env	lost keys	ALIBABA_QUOTA_AK" "$out"
lacks "12d no value reaches the output" "$CANARY" "$out"
out=$(s12r check); rc=$?
eq "12d HIMMEL_REPO steers a copy in another checkout to the fixture .env" 3 "$rc"
has "12d and the loss only that .env holds is named" "LOSS	.env	lost keys	ALIBABA_QUOTA_AK" "$out"
out=$(s12o check); rc=$?
eq "12d control: without HIMMEL_REPO that copy reads its own checkout" 0 "$rc"
has "12d control: and reads unknown" "UNKNOWN	.env	no file found	$OTHER/.env" "$out"

CACHE13="$S12/cache13"
mkdir -p "$CACHE13"
s13() { ( cd "$BUCKET" && env -u HIMMEL_CONFIG_AUDIT_ENV_FILE -u HIMMEL_REPO HIMMEL_CONFIG_DIR="$S12/.himmel" HIMMELCTL_CACHE_DIR="$CACHE13" bash "$WT/scripts/lib/config-audit.sh" "$@" ); }
s12 accept >/dev/null
printf 'JIRA_PROJECT_KEY=HIMMEL\nHIMMEL_CACHE_ONLY_KEY=%s\n' "$CANARY" > "$CACHE13/.env"
cp "$S12_STATE/watch.json" "$S12/watch.before"
out=$(s13 accept 2>&1); rc=$?
eq "13 accept with a new cache .env over a recorded checkout .env exits 1" 1 "$rc"
if cmp -s "$S12/watch.before" "$S12_STATE/watch.json"; then pass "13 and leaves watch.json unchanged"; else fail "13 accept rewrote watch.json"; fi
has "13 the refusal names the live route" "accept --live" "$out"
lacks "13 and never advises HIMMEL_REPO while the cache .env is read first" "set HIMMEL_REPO" "$out"
out=$(s13 accept --live 2>&1); rc=$?
eq "13 accept --live onto the live cache .env exits 0" 0 "$rc"
has "13 and records the cache .env" "HIMMEL_CACHE_ONLY_KEY" "$(cat "$S12_STATE/watch.json" 2>/dev/null)"
rm -f "$S12_STATE/watch.json"
s13 watch 2>/dev/null
has "13 control: a first watch records the cache .env" "HIMMEL_CACHE_ONLY_KEY" "$(cat "$S12_STATE/watch.json" 2>/dev/null)"
out=$(s12 accept 2>&1); rc=$?
eq "13 accept from a caller without that cache dir exits 1" 1 "$rc"
has "13 the refusal names the cache dir route" "HIMMELCTL_CACHE_DIR=$CACHE13" "$out"
lacks "13 and never advises HIMMEL_REPO for a recorded cache .env" "set HIMMEL_REPO" "$out"
: > "$ALERTS"

mv "$CACHE13/.env" "$S12/cache.away"
out=$(s13 check); rc=$?
eq "13a a recorded cache .env deleted with the checkout .env present exits 3" 3 "$rc"
has "13a and is a deleted LOSS" "LOSS	.env	deleted	" "$out"
has "13a at the cache path" "$CACHE13/.env" "$out"
out=$(s12 check); rc=$?
eq "13a a caller with another cache dir reads the same LOSS" 3 "$rc"
s13 watch 2>/dev/null
eq "13a watch alerts the deletion once" 1 "$(wc -l < "$ALERTS" | tr -d ' ')"
has "13a the alert names the deleted cache .env" "$CACHE13/.env deleted" "$(cat "$ALERTS")"
has "13a and the baseline keeps the cache .env" "HIMMEL_CACHE_ONLY_KEY" "$(cat "$S12_STATE/watch.json" 2>/dev/null)"

mv "$PRIM/.env" "$S12/env.away"
out=$(s13 check); rc=$?
eq "13b the same with the checkout .env absent exits 3" 3 "$rc"
has "13b and is a deleted LOSS" "LOSS	.env	deleted	" "$out"
mv "$S12/env.away" "$PRIM/.env"

out=$(s13 accept 2>&1); rc=$?
eq "13b accept takes the cache .env removal" 0 "$rc"
lacks "13b and records the checkout .env" "HIMMEL_CACHE_ONLY_KEY" "$(cat "$S12_STATE/watch.json" 2>/dev/null)"
: > "$ALERTS"
mv "$S12/cache.away" "$CACHE13/.env"
out=$(s13 check); rc=$?
eq "13c a cache .env appearing after a checkout .env was recorded exits 0" 0 "$rc"
has "13c and reads unknown" "UNKNOWN	.env	not the recorded file	$CACHE13/.env" "$out"
s13 watch 2>/dev/null
eq "13c watch sends no alert" 0 "$(wc -l < "$ALERTS" | tr -d ' ')"
git -C "$PRIM" worktree remove --force "$WT" 2>/dev/null
rm -rf "$S12"

mkdir -p "$TMP/k14/bin" "$TMP/k14/bridge"
# shellcheck disable=SC2016 # $* belongs to the generated stub
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s"\n' "$TMP/k14/bun.log" > "$TMP/k14/bin/bun"
chmod +x "$TMP/k14/bin/bun"
printf '{"allowFrom":["-100777","555"]}\n' > "$TMP/k14/access.json"
(
    unset HIMMEL_CONFIG_ALERT_CMD
    # shellcheck disable=SC1090
    . "$CA"
    PATH="$TMP/k14/bin:$PATH" BRIDGE_ROOT="$TMP/k14/bridge" TELEGRAM_ACCESS_PATH="$TMP/k14/access.json" _ca_alert "a key was lost"
)
has "14 the DM runs chief-route.ts reply --kind config-audit, text unchanged" "chief-route.ts reply --kind config-audit 555 a key was lost" "$(cat "$TMP/k14/bun.log" 2>/dev/null)"

mkdir -p "$TMP/k14/bridge/consoles"
printf 'old inbox\n' > "$TMP/k14/bridge/consoles/chief-a.md"
# shellcheck disable=SC2016 # the variables belong to the generated stub
printf '#!/usr/bin/env bash\n[ "$3" = thread:mcp:a ] && cat >> "%s"\n' "$TMP/k14/thread" > "$TMP/k14/bin/t3-send"
chmod +x "$TMP/k14/bin/t3-send"
loss_alert() (
    unset HIMMEL_CONFIG_ALERT_CMD MERGE_BLOCK_ALERT_CMD HIMMEL_API_ALERT_CMD MERGE_WATCH_ALERT_BRIDGE_ROOT HIMMEL_CONSOLE_NAME
    # shellcheck disable=SC1090
    . "$CA"
    BRIDGE_ROOT="$TMP/k14/bridge" TELEGRAM_ACCESS_PATH="$TMP/k14/no-access.json" \
        MERGE_BLOCK_ALERT_T3_SEND="$TMP/k14/bin/t3-send" _ca_alert "a key was lost"
)
rc=0; loss_alert || rc=$?
eq "14b an old chief inbox alone is no delivery" 1 "$rc"
eq "14b and gets no line" "old inbox" "$(cat "$TMP/k14/bridge/consoles/chief-a.md")"
printf '{"thread":"thread:mcp:a"}\n' > "$TMP/k14/bridge/consoles/chief-a.t3.json"
rc=0; loss_alert || rc=$?
eq "14c a registered chief's thread takes the alert" "0 [config-audit] a key was lost" "$rc $(cat "$TMP/k14/thread" 2>/dev/null)"

new_station; put_station "$V1"
st watch 2>/dev/null
whole=$(cat "$S10/.himmel/config.json")
: > "$S10/.himmel/config.json"
( sleep 1; printf '%s\n' "$whole" > "$S10/.himmel/config.json" ) & wp=$!
HIMMEL_CONFIG_AUDIT_REREAD_MS=3000 st watch 2>/dev/null; rc=$?
wait "$wp"
eq "15a the watch pass exits 0" 0 "$rc"
eq "15a a config.json truncated at the first read and whole at the re-read raises no alert" 0 "$(wc -l < "$ALERTS" | tr -d ' ')"
out=$(st check); rc=$?
eq "15a and the set reads healthy" 0 "$rc"
new_station; put_station "$V1"
st watch 2>/dev/null
whole=$(cat "$S10/.himmel/config.json")
printf '{"policy":' > "$S10/.himmel/config.json"
( sleep 1; printf '%s\n' "$whole" > "$S10/.himmel/config.json" ) & wp=$!
HIMMEL_CONFIG_AUDIT_REREAD_MS=3000 st watch 2>/dev/null; rc=$?
wait "$wp"
eq "15b the watch pass exits 0" 0 "$rc"
eq "15b a half-written config.json at the first read and whole at the re-read raises no alert" 0 "$(wc -l < "$ALERTS" | tr -d ' ')"
for bad in soon 9999999 000000; do
    new_station; put_station "$V1"
    st watch 2>/dev/null; rc=$?
    eq "15d baseline watch ($bad) exits 0" 0 "$rc"
    whole=$(cat "$S10/.himmel/config.json")
    : > "$S10/.himmel/config.json"
    ( sleep 1; printf '%s\n' "$whole" > "$S10/.himmel/config.json" ) & wp=$!
    HIMMEL_CONFIG_AUDIT_REREAD_MS=$bad st watch 2>/dev/null; rc=$?
    wait "$wp"; wrc=$?
    eq "15d the repair writer ($bad) exits 0" 0 "$wrc"
    eq "15d a delay of '$bad' keeps the default wait: the watch pass exits 0" 0 "$rc"
    eq "15d a delay of '$bad' keeps the default wait: the repair lands inside it, no alert" 0 "$(wc -l < "$ALERTS" | tr -d ' ')"
done
new_station; put_station "$V1"
st watch 2>/dev/null
printf '{"version":1}\n' > "$S10/.himmel/config.json"
HIMMEL_CONFIG_AUDIT_REREAD_MS=300 st watch 2>/dev/null
eq "15c control: a key really removed still alerts once" 1 "$(wc -l < "$ALERTS" | tr -d ' ')"
has "15c control: the alert names the lost key" "policy.HIMMEL_FLEET_CAP" "$(cat "$ALERTS")"
has "15c control: the alert carries the restore line" "Restore: /config restore" "$(cat "$ALERTS")"
HIMMEL_CONFIG_AUDIT_REREAD_MS=300 st watch 2>/dev/null
eq "15c control: the same loss does not alert twice" 1 "$(wc -l < "$ALERTS" | tr -d ' ')"

DAYS="$S10_STATE/watch-days.jsonl"
at() { HIMMEL_CONFIG_AUDIT_NOW="$1" st watch 2>/dev/null; }
day() { jq -r "select(.day == \"$1\") | $2" "$DAYS" 2>/dev/null; }
rows() { jq -r .day "$DAYS" 2>/dev/null | wc -l | tr -d ' '; }

new_station; put_station "$V1"
at 2026-03-01T00:00:00Z; at 2026-03-01T00:01:00Z
eq "20a a quiet pass counts in the day row" "2 0 0 0" "$(day 2026-03-01 '"\(.runs) \(.failed) \(.alerts) \(.rereads)"')"
eq "20a the row has its first and last pass" "2026-03-01T00:00:00Z 2026-03-01T00:01:00Z" "$(day 2026-03-01 '"\(.first) \(.last)"')"
eq "20a one row per day" 1 "$(rows)"
at 2026-03-01T00:11:00Z
eq "20b a ten minute step is no gap" 0 "$(day 2026-03-01 '.gaps | length')"
at 2026-03-01T02:00:00Z
eq "20b a longer step is a gap in the row" "2026-03-01T00:11:00Z 2026-03-01T02:00:00Z" "$(day 2026-03-01 '.gaps[] | join(" ")')"
lacks "20c the record holds no value" "$CANARY" "$(cat "$DAYS" 2>/dev/null)"
lacks "20c the record holds no key name" "HIMMEL_FLEET_CAP" "$(cat "$DAYS" 2>/dev/null)"

mv "$S10_STATE/watch.json" "$TMP/watch.keep"; mkdir "$S10_STATE/watch.json"
at 2026-03-01T02:01:00Z; rc=$?
rmdir "$S10_STATE/watch.json"; mv "$TMP/watch.keep" "$S10_STATE/watch.json"
eq "20d control: a pass that cannot save its snapshot exits 1" 1 "$rc"
eq "20d and counts as failed, not as quiet" "5 1" "$(day 2026-03-01 '"\(.runs) \(.failed)"')"
mv "$S10_STATE/backups" "$TMP/backups.keep"; : > "$S10_STATE/backups"
at 2026-03-01T02:02:00Z; rc=$?
rm -f "$S10_STATE/backups"; mv "$TMP/backups.keep" "$S10_STATE/backups"
eq "20e control: a pass that cannot keep a healthy backup exits 4" 4 "$rc"
eq "20e and counts as failed" "6 2" "$(day 2026-03-01 '"\(.runs) \(.failed)"')"

printf '{"version":1}\n' > "$S10/.himmel/config.json"
at 2026-03-01T02:03:00Z
eq "20f control: a real loss still alerts" 1 "$(wc -l < "$ALERTS" | tr -d ' ')"
eq "20f and the alert and its second read are counted" "1 1" "$(day 2026-03-01 '"\(.alerts) \(.rereads)"')"

at 2026-04-29T00:00:00Z
eq "20g control: a row 59 days old is kept" 2 "$(rows)"
at 2026-04-30T00:00:00Z
eq "20g a row 60 days old is dropped" 2 "$(rows)"
eq "20g the two most recent dates survived" "2026-04-29 2026-04-30" "$(jq -sr 'map(.day) | sort | join(" ")' "$DAYS")"
out=$(HIMMEL_CONFIG_AUDIT_NOW=2026-05-01T00:00:00Z st week 2>&1)
has "20g a day after recording began can have no passes" "2026-05-01  no passes" "$out"
at 2026-06-29T12:00:00Z
eq "20g the restart keeps no expired dates" "2026-06-29" "$(jq -r .day "$DAYS")"
at 2026-06-29T12:01:00Z
out=$(HIMMEL_CONFIG_AUDIT_NOW=2026-06-29T12:02:00Z st week 2>&1)
has "20g the day before a restart was quiet" "2026-06-28  no passes" "$out"
has "20g a long outage survives pruning" "gap 2026-06-23T00:00:00Z to 2026-06-29T12:00:00Z" "$out"
out=$(HIMMEL_TEST_FIXTURE=0 HIMMEL_CONFIG_AUDIT_NOW=2099-01-01T00:00:00Z st week 2>&1)
has "20g ordinary reports still show a week" "watch passes, last seven days" "$out"
lacks "20g an inherited fixture date cannot advance an ordinary report" "up to 2099-01-01" "$out"

new_station; put_station "$V1"
at 2026-03-01T12:00:00Z; at 2026-03-01T12:01:00Z
printf 'TELEGRAM_GROUP_CHAT_ID=-1\n' >> "$S10/.himmel/himmel.conf"
at 2026-03-01T12:02:00Z
put_station "$V1"
at 2026-03-01T12:03:00Z
printf '{"version":1}\n' > "$S10/.himmel/config.json"
at 2026-03-02T00:00:00Z
jq -c '.ts = "2026-03-01T12:02:00Z"' "$S10_STATE/alerts.jsonl" > "$TMP/alerts.dated"
later=$(tail -n 1 "$TMP/alerts.dated" | jq -c '.ts = "2026-03-02T00:06:00Z"')
printf '%s\n' "$later" >> "$TMP/alerts.dated"
cp "$TMP/alerts.dated" "$S10_STATE/alerts.jsonl"
before=$(cksum "$DAYS" "$S10_STATE/alerts.jsonl") || fail "20h cannot checksum the original records"
out=$(HIMMEL_CONFIG_AUDIT_NOW=2026-03-02T00:05:00Z st week 2>&1); rc=$?
eq "20h week exits 0" 0 "$rc"
has "20h week prints the day counts" "2026-03-01  first 12:00:00Z  last 12:03:00Z  runs 4  failed 0  alerts 1" "$out"
has "20h days before the first record are unknown" "2026-02-28  no history" "$out"
has "20h a gap inside the window is named" "gap 2026-03-01T12:03:00Z to 2026-03-02T00:00:00Z (717 min)" "$out"
lacks "20h a new installation has no invented gap" "gap 2026-02-24T00:00:00Z" "$out"
has "20h only the interval between recorded passes is a gap" "gaps over ten minutes: 1" "$out"
has "20h the retired key alert is listed apart" "alerts naming only TELEGRAM_GROUP_CHAT_ID: 1" "$out"
has "20h the other alert is counted, the one after the printed end is not" "other alerts: 1" "$out"
has "20h the mixed alert names the missing policy key" "lost keys: policy.HIMMEL_FLEET_CAP" "$out"
lacks "20h week prints no value" "$CANARY" "$out"
after=$(cksum "$DAYS" "$S10_STATE/alerts.jsonl") || fail "20h cannot checksum the records after week"
eq "20h week writes nothing" "$before" "$after"
out=$(HIMMEL_CONFIG_AUDIT_NOW=2026-03-02T01:00:00Z st week 2>&1)
has "20h a watcher that stopped shows as a gap up to now" "gap 2026-03-02T00:00:00Z to 2026-03-02T01:00:00Z (60 min)" "$out"
out=$(HIMMEL_CONFIG_AUDIT_NOW=2026-03-09T00:10:01Z st week 2>&1)
has "20h a gap after known history is clipped to the window" "gap 2026-03-03T00:00:00Z to 2026-03-09T00:10:01Z" "$out"
printf '{"day":"2026-03-03","gaps":[]}\n' >> "$DAYS"
out=$(HIMMEL_CONFIG_AUDIT_NOW=2026-03-02T00:10:01Z st week 2>&1)
has "20h an extra second over ten minutes is visible" "gap 2026-03-02T00:00:00Z to 2026-03-02T00:10:01Z (10 min 1 s)" "$out"
out=$(HIMMEL_CONFIG_AUDIT_NOW=2026-03-03T01:00:00Z st week 2>&1)
has "20h an incomplete day row cannot hide the week" "2026-03-03  no passes" "$out"
jq -c '.gaps += [null]' "$DAYS" > "$TMP/invalid-gap" || fail "20h cannot build the damaged record"
cp "$TMP/invalid-gap" "$DAYS" || fail "20h cannot install the damaged record"
out=$(HIMMEL_CONFIG_AUDIT_NOW=2026-03-03T01:00:00Z st week 2>&1); rc=$?
eq "20h a malformed gap cannot stop the report" 0 "$rc"
has "20h a malformed gap does not hide a valid day" "2026-03-01  first 12:00:00Z" "$out"
has "20h a malformed gap does not count" "gaps over ten minutes: 2" "$out"

new_station; put_station "$V1"
at 2026-03-01T00:00:00Z
mkdir "$DAYS.lock"; printf '%s\n' "$$" > "$DAYS.lock.pid"
touch -t 202001010000 "$DAYS.lock"
err=$(HIMMEL_CONFIG_AUDIT_NOW=2026-03-01T00:01:00Z st watch 2>&1); rc=$?
eq "20j a pass that finds the row locked exits 0" 0 "$rc"
has "20j and says the record was not written" "the day record was not written" "$err"
eq "20j and does not write under the other pass" 1 "$(day 2026-03-01 '.runs')"
true & dead=$!; wait "$dead"
printf '%s\n' "$dead" > "$DAYS.lock.pid"
touch "$DAYS.lock"
at 2026-03-01T00:02:00Z
eq "20j a lock just left by a killed pass is taken over" 2 "$(day 2026-03-01 '.runs')"
eq "20j and released" absent "$([ -e "$DAYS.lock" ] && echo present || echo absent)"

new_station; put_station "$V1"
st watch 2>/dev/null
rm -f "$DAYS"; mkdir "$DAYS"
err=$(st watch 2>&1); rc=$?
eq "20i an unwritable record leaves the exit code" 0 "$rc"
has "20i and says so" "the day record was not written" "$err"
printf '{"version":1}\n' > "$S10/.himmel/config.json"
st watch 2>/dev/null; rc=$?
eq "20i a loss with an unwritable record exits 0" 0 "$rc"
eq "20i and still alerts" 1 "$(wc -l < "$ALERTS" | tr -d ' ')"

new_station; put_station "$V1"
start=$(date -u +%Y-%m-%dT%H:%M:%SZ)
at 2001-02-03T04:05:06Z
printf '{"version":1}\n' > "$S10/.himmel/config.json"
at 2001-02-03T04:06:06Z
HIMMEL_CONFIG_AUDIT_NOW=2001-02-03T04:07:06Z st denied "$S10/.himmel/config.json" write --script probe 2>/dev/null
real_time() { if [[ "$2" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ && ! "$2" < "$start" ]]; then pass "$1"; else fail "$1 — got '$2', not a time from $start on"; fi; }
real_time "20k an alert row carries the real time" "$(jq -r .ts "$S10_STATE/alerts.jsonl" | tail -n 1)"
real_time "20k an audit row carries the real time" "$(jq -r 'select(.denied == true) | .ts' "$S10_STATE/audit.jsonl" | tail -n 1)"
real_time "20k a backup carries the real time" "$(cat "$S10_STATE"/backups/*/manifest.json | jq -r .ts | sort | head -n 1)"
eq "20k the day row carries the given time" "2001-02-03T04:06:06Z" "$(day 2001-02-03 .last)"
rm -rf "$S10"

S16="$TMP/s16"
st16() { HIMMEL_CONFIG_DIR="$S16/.himmel" HIMMEL_CONFIG_AUDIT_ENV_FILE="$S16/clone/.env" bash "$CA" "$@"; }
sums16() { cksum "$S16/clone/.env" "$S16/.himmel/himmel.conf" "$S16/.himmel/config.json"; }
rows16() { cat "$S16/.himmel/state/config-audit/audit.jsonl" 2>/dev/null | grep -c '"action":"restore"'; }
station16() {
    rm -rf "$S16"; mkdir -p "$S16/.himmel" "$S16/clone"
    printf 'GOOGLE_API_KEY=%s-g\nGEMINI_API_KEY=%s-old\nSHARED=env\n' "$CANARY" "$CANARY" > "$S16/clone/.env"
    printf 'SHARED=conf\nHIMMEL_INITIATIVE=execute\n' > "$S16/.himmel/himmel.conf"
    printf '{"version":1,"policy":{"HIMMEL_FLEET_CAP":"40"},"telegram":{"chats":{"a":"1","b":"2"}}}\n' > "$S16/.himmel/config.json"
    b16=$(st16 pre "$S16/.himmel/config.json" --script test)
    printf 'GEMINI_API_KEY=%s-new\nSHARED=env2\nNEWER_KEY=%s-n\n' "$CANARY" "$CANARY" > "$S16/clone/.env"
    printf 'SHARED=conf2\nHIMMEL_INITIATIVE=newer\n' > "$S16/.himmel/himmel.conf"
    printf '{"version":1,"policy":{"HIMMEL_FLEET_CAP":"8"},"telegram":{"default_chief":"x"}}\n' > "$S16/.himmel/config.json"
}

station16; conf16=$(cat "$S16/.himmel/himmel.conf"); cfg16=$(cat "$S16/.himmel/config.json")
out=$(st16 restore "$b16" --key GOOGLE_API_KEY --script test-restore 2>&1); rc=$?
eq "16a a --key restore exits 0" 0 "$rc"
eq "16a it changes only that key in .env" "$(printf 'GEMINI_API_KEY=%s-new\nSHARED=env2\nNEWER_KEY=%s-n\nGOOGLE_API_KEY=%s-g' "$CANARY" "$CANARY" "$CANARY")" "$(cat "$S16/clone/.env")"
eq "16a himmel.conf is untouched" "$conf16" "$(cat "$S16/.himmel/himmel.conf")"
eq "16a config.json is untouched" "$cfg16" "$(cat "$S16/.himmel/config.json")"
row=$(tail -n 1 "$S16/.himmel/state/config-audit/audit.jsonl")
has "16a the audit row is a restore adding only that key" '"keys_added":["GOOGLE_API_KEY"],"keys_removed":[],"keys_changed":[]' "$row"
has "16a the audit row says restore" '"action":"restore"' "$row"
lacks "16a no value reaches the output" "$CANARY" "$out"
st16 restore "$b16" --key GEMINI_API_KEY >/dev/null 2>&1
eq "16a a changed key is replaced in its place" "GEMINI_API_KEY=$CANARY-old" "$(head -n 1 "$S16/clone/.env")" # tail-pipe-ok: a fixture file, not a gate
st16 restore "$b16" --key telegram.chats >/dev/null 2>&1
eq "16b a config.json key restores alone" '{"version":1,"policy":{"HIMMEL_FLEET_CAP":"8"},"telegram":{"default_chief":"x","chats":{"a":"1","b":"2"}}}' \
    "$(node -e 'process.stdout.write(JSON.stringify(JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"))))' "$S16/.himmel/config.json")"
before=$(sums16)
out=$(st16 restore "$b16" --key NEWER_KEY 2>&1); rc=$?
eq "16c a key the backup lacks is refused" 1 "$rc"
has "16c and says so" "result=no-key id=$b16 key=NEWER_KEY" "$out"
out=$(st16 restore "$b16" --key SHARED 2>&1); rc=$?
eq "16c a key two files hold is refused without --file" 1 "$rc"
has "16c and names the files" "result=ambiguous-key id=$b16 key=SHARED files=.env,himmel.conf" "$out"
out=$(st16 restore "$b16" --file settings.json 2>&1); rc=$?
eq "16c a file the backup lacks is refused" 1 "$rc"
has "16c and names it" "result=no-file id=$b16 file=settings.json" "$out"
eq "16c a refused restore writes no file" "$before" "$(sums16)"
st16 restore "$b16" --key SHARED --file himmel.conf >/dev/null 2>&1
eq "16c --key with --file changes that file's key" "$(printf 'SHARED=conf\nHIMMEL_INITIATIVE=newer')" "$(cat "$S16/.himmel/himmel.conf")"
has "16c and leaves the other file's key" "SHARED=env2" "$(cat "$S16/clone/.env")"

station16
printf 'HIMMEL_INITIATIVE=legacy\nLUNA_VAULT_PATH=/fixture\n' >> "$S16/clone/.env"
leg16=$(st16 pre "$S16/.himmel/config.json" --script test)
printf 'LUNA_VAULT_PATH=/fixture\n' > "$S16/clone/.env"; conf16=$(cat "$S16/.himmel/himmel.conf")
out=$(st16 restore "$leg16" --key HIMMEL_INITIATIVE --file .env 2>&1)
has "16i a legacy key goes back into .env" "HIMMEL_INITIATIVE=legacy" "$(cat "$S16/clone/.env")"
has "16i and says migrate-env.sh was not run" "migrate-env.sh was not run" "$out"
lacks "16i and no map-forward runs" "mapping forward" "$out"
eq "16i himmel.conf is untouched" "$conf16" "$(cat "$S16/.himmel/himmel.conf")"
station16
printf '{"version":1,"telegram":{"chats":{"a":"1","c":"3"}}}\n' > "$S16/.himmel/config.json"; before=$(sums16)
out=$(st16 restore "$b16" --key telegram.chats 2>&1); rc=$?
eq "16j a --key restore that would drop a newer sub-key is refused" 1 "$rc"
has "16j and names it" "plan config.json remove: telegram.chats.c" "$out"
eq "16j and writes no file" "$before" "$(sums16)"

station16
printf '{"version":1,"z\\nrestored .env %s":1}\n' "$S16/clone/.env" > "$S16/.himmel/config.json"
out=$(st16 restore "$b16" 2>&1); rc=$?
eq "16k a key name holding a newline: the restore is still refused" 1 "$rc"
eq "16k it forges no restore row" 0 "$(rows16)"
station16
printf '{"version":1,"a?b":1}\n' > "$S16/.himmel/config.json"
q16=$(st16 pre "$S16/.himmel/config.json" --script test)
printf '{"version":1,"a\\nb":1}\n' > "$S16/.himmel/config.json"; before=$(sums16)
out=$(st16 restore "$q16" 2>&1); rc=$?
eq "16k2 two key names that differ only by a control character stay two keys" 1 "$rc"
eq "16k2 and the live one is not deleted" "$before" "$(sums16)"
station16
printf '{"version":1,"neg":-0,"policy":{"HIMMEL_FLEET_CAP":"8"}}\n' > "$S16/.himmel/config.json"; before=$(sums16)
out=$(st16 restore "$b16" --key policy.HIMMEL_FLEET_CAP 2>&1); rc=$?
eq "16m2 a --key restore that would rewrite -0 is refused" 1 "$rc"
eq "16m2 and writes no file" "$before" "$(sums16)"
station16
printf 'HIMMEL_INITIATIVE=legacy\n' >> "$S16/clone/.env"
leg16=$(st16 pre "$S16/.himmel/config.json" --script test)
printf 'SHARED=env2\n' > "$S16/clone/.env"
out=$(st16 restore "$leg16" --file .env 2>&1); rc=$?
eq "16l a --file .env restore of a legacy copy exits 0" 0 "$rc"
lacks "16l and never maps keys into the other files" "mapping forward" "$out"
has "16l and says migrate-env.sh was not run" "migrate-env.sh was not run" "$out"
station16
printf '{"version":1,"big":9007199254740993,"policy":{"HIMMEL_FLEET_CAP":"8"}}\n' > "$S16/.himmel/config.json"; before=$(sums16)
out=$(st16 restore "$b16" --key policy.HIMMEL_FLEET_CAP 2>&1); rc=$?
eq "16m a --key restore that would round another number is refused" 1 "$rc"
has "16m and says why" "result=inexact-number id=$b16 file=config.json" "$out"
eq "16m and writes no file" "$before" "$(sums16)"
station16
printf '{"version":1,"__proto__":"p"}\n' > "$S16/.himmel/config.json"
pro16=$(st16 pre "$S16/.himmel/config.json" --script test)
printf '{"version":1}\n' > "$S16/.himmel/config.json"
out=$(st16 restore "$pro16" --key __proto__ 2>&1); rc=$?
eq "16n a __proto__ key is never reported as restored" 1 "$rc"

station16; env16=$(cat "$S16/clone/.env"); cfg16=$(cat "$S16/.himmel/config.json")
out=$(st16 restore "$b16" --file himmel.conf 2>&1); rc=$?
eq "16d a --file restore exits 0" 0 "$rc"
eq "16d it puts back that file" "$(printf 'SHARED=conf\nHIMMEL_INITIATIVE=execute')" "$(cat "$S16/.himmel/himmel.conf")"
eq "16d .env is untouched" "$env16" "$(cat "$S16/clone/.env")"
eq "16d config.json is untouched" "$cfg16" "$(cat "$S16/.himmel/config.json")"

station16; before=$(sums16)
out=$(st16 restore "$b16" 2>&1); rc=$?
eq "16e a whole restore that would drop keys is refused" 1 "$rc"
has "16e it names the .env key it would remove" "plan .env remove: NEWER_KEY" "$out"
has "16e it names the config.json key it would remove" "plan config.json remove: telegram.default_chief" "$out"
has "16e it names the keys it would change" "plan himmel.conf change: HIMMEL_INITIATIVE,SHARED" "$out"
has "16e it says nothing was written" "result=refused-removes-keys id=$b16" "$out"
eq "16e the refused restore writes no file" "$before" "$(sums16)"
eq "16e and leaves no restore row" 0 "$(rows16)"
lacks "16e no value reaches the output" "$CANARY" "$out"
out=$(st16 restore "$b16" --file .env 2>&1); rc=$?
eq "16e a --file restore that would drop keys is refused too" 1 "$rc"
eq "16e and writes no file" "$before" "$(sums16)"
out=$(st16 restore "$b16" --yes 2>&1); rc=$?
eq "16f with --yes the whole restore runs" 0 "$rc"
has "16f it still prints what it removes" "plan .env remove: NEWER_KEY" "$out"
lacks "16f the removed key is gone" "NEWER_KEY" "$(cat "$S16/clone/.env")"

station16
st16 restore "$b16" --yes >/dev/null 2>&1
printf 'GEMINI_API_KEY=%s-newer\nSHARED=env\n' "$CANARY" > "$S16/clone/.env"
out=$(st16 restore "$b16" 2>&1); rc=$?
eq "16g control: a whole restore that drops no key runs without --yes" 0 "$rc"
has "16g control: and restores" "result=restored id=$b16" "$out"
printf '{"version":\n' > "$S16/.himmel/config.json"; before=$(sums16)
out=$(st16 restore "$b16" 2>&1); rc=$?
eq "16h an unparseable live config.json, whose keys cannot be named, needs --yes" 1 "$rc"
has "16h and says why" "plan config.json remove: unknown (the live file cannot be parsed)" "$out"
eq "16h and writes no file" "$before" "$(sums16)"
rm -rf "$S16"

L="$TMP/lock"; mkdir -p "$L/.himmel" "$L/other"
lf="$L/.himmel/config.json"
printf '{"version":1}\n' > "$lf"
lst() { HIMMEL_CONFIG_DIR="$L/.himmel" bash "$CA" "$@" 2>/dev/null; }
lst lock "$lf" --pid "$$"; eq "18a lock takes a free file" 0 "$?"
lk=""
for d in "$L/.himmel/state/config-audit/locks"/config.json-*; do [ -d "$d" ] && lk="$d"; done
eq "18a the lock directory is named for the file" yes "$([ -n "$lk" ] && echo yes || echo no)"
[ -n "$lk" ] || lk="$L/absent-lock"
lst lock "$lf" --pid "$$" --timeout 1; eq "18a a second lock of a live holder exits 75" 75 "$?"
lst unlock "$lf" --pid 1; eq "18d unlock by another pid exits 1" 1 "$?"
eq "18d and leaves the lock" yes "$([ -d "$lk" ] && echo yes || echo no)"
lst unlock "$lf" --pid "$$"; eq "18d unlock by the holder exits 0" 0 "$?"
eq "18d and releases it" no "$([ -d "$lk" ] && echo yes || echo no)"
mkdir "$lk"; rm -f "$lk.pid"; touch -t 200001010000 "$lk"
lst lock "$lf" --pid "$$" --timeout 1; eq "18b an old lock with no holder file is reclaimed" 0 "$?"
lst unlock "$lf" --pid "$$"
mkdir "$lk"; echo 999999999 > "$lk.pid"; touch -t 200001010000 "$lk"
lst lock "$lf" --pid "$$" --timeout 1; eq "18c a dead holder is reclaimed" 0 "$?"
eq "18c the recorded holder is the --pid value" "$$" "$(cat "$lk.pid" 2>/dev/null)"
lst unlock "$lf" --pid "$$"

strict() { HIMMEL_CONFIG_DIR="$L/other" node -e '
    const [lib, verb, file, id] = process.argv.slice(1);
    const a = require(lib);
    try {
      if (verb === "pre") console.log(a.preStrict(file, "test"));
      else console.log(a.postStrict(file, "test", id).ok);
    } catch (e) { console.log("threw"); process.exit(1); }' "$@"; }
mkdir -p "$L/nosh"; cp "$HERE/config-audit.cjs" "$L/nosh/"
out=$(strict "$L/nosh/config-audit.cjs" pre "$lf" 2>/dev/null); eq "18e preStrict with no script throws" "threw" "$out"
sid=$(strict "$HERE/config-audit.cjs" pre "$lf" 2>/dev/null)
case "$sid" in [0-9]*T[0-9]*Z-*) pass "18f preStrict follows the target's directory" ;; *) fail "18f preStrict printed '$sid'" ;; esac
eq "18f control: plain pre with another station directory backs up nothing" "" "$(HIMMEL_CONFIG_DIR="$L/other" bash "$CA" pre "$lf" --script test)"
eq "18g postStrict reports a written row" true "$(strict "$HERE/config-audit.cjs" post "$lf" "$sid" 2>/dev/null)"
if [ "$(id -u)" != 0 ]; then
    chmod 444 "$L/.himmel/state/config-audit/audit.jsonl"
    eq "18g postStrict reports a row it cannot append" false "$(strict "$HERE/config-audit.cjs" post "$lf" "$sid" 2>/dev/null)"
    chmod 600 "$L/.himmel/state/config-audit/audit.jsonl"
else
    echo "SKIP 18g running as root"
fi

bc() { HIMMEL_CONFIG_DIR="$L/.himmel" node -e '
    const b = require(process.argv[1]);
    const [verb, key, n] = process.argv.slice(2);
    if (verb === "explain") { const r = b.explain(key); console.log(r.layer + " " + r.value + " " + require("path").basename(r.file)); }
    else for (let i = 1; i <= Number(n); i += 1) b.upsertConfEntries(b.confPath(), [[key, String(i)]]);
    ' "$REPO/scripts/himmelctl/lib/behaviour-config.js" "$@"; }
printf 'CR_APP=conf\n' > "$L/.himmel/himmel.conf"
eq "18h explain names the winning layer" "himmel.conf conf himmel.conf" "$(bc explain CR_APP)"
printf 'CR_APP=local\n' > "$L/.himmel/himmel.conf.local"
eq "18h the local file wins" "himmel.conf.local local himmel.conf.local" "$(bc explain CR_APP)"
eq "18h an unset key is default" "default  himmel.conf" "$(bc explain CR_PROFILE)"
bc upsert K_ONE 20 & one=$!
bc upsert K_TWO 20 & two=$!
wait "$one"; eq "18i the first writer exits 0" 0 "$?"
wait "$two"; eq "18i the second writer exits 0" 0 "$?"
has "18i the first key holds" "K_ONE=20" "$(cat "$L/.himmel/himmel.conf")"
has "18i the second key holds" "K_TWO=20" "$(cat "$L/.himmel/himmel.conf")"

U="$TMP/txn"; mkdir -p "$U/.himmel"
uf="$U/.himmel/config.json"
upd() {
    HIMMELCTL_OPERATOR_PROC="$REPO/scripts/himmelctl/test/fixtures/operator-proc-clean" \
    HIMMEL_LUNA_CONFIG_PATH="$uf" HIMMEL_CONFIG_AUDIT_ENV_FILE="$U/no.env" node -e '
        const l = require(process.argv[1]);
        const [kind, ready] = process.argv.slice(2);
        if (ready) require("fs").writeFileSync(ready, "started\n");
        try {
          l.update((d) => {
            if (kind === "protected") d.policy = { limits: { fleetCap: 2 } };
            else d.reports = { ...d.reports, report_day: "utc" };
          });
          console.log("wrote");
        } catch (e) { console.log(e.message); process.exit(1); }' \
        "$REPO/scripts/himmelctl/lib/luna-config.js" "$@"
}
ulock() { HIMMEL_CONFIG_DIR="$U/.himmel" bash "$CA" "$@"; }

printf '{"version":1}\n' > "$uf"; mkfifo "$U/ready"
ulock lock "$uf" --pid "$$" >/dev/null 2>&1
upd reports "$U/ready" > "$U/b.out" 2>&1 & bpid=$!
read -r _ < "$U/ready"
printf '{"version":1,"reports":{"shift_idle_min":30}}\n' > "$uf"
ulock unlock "$uf" --pid "$$" >/dev/null 2>&1
wait "$bpid"; eq "19n the blocked update finishes" 0 "$?"
eq "19n both writers' keys hold" '{"shift_idle_min":30,"report_day":"utc"}' "$(jq -c '.reports' "$uf")"

printf '{"version":1}\n' > "$uf"; before=$(cat "$uf")
ulock lock "$uf" --pid "$$" >/dev/null 2>&1
out=$(upd protected 2>&1); eq "19o a protected update against a held lock exits 1" 1 "$?"
has "19o and says why" "another writer holds the lock" "$out"
eq "19o and changes nothing" "$before" "$(cat "$uf")"
ulock unlock "$uf" --pid "$$" >/dev/null 2>&1

if [ "$(id -u)" != 0 ]; then
    export HIMMEL_CONFIG_AUDIT_DIR="$U/audit"
    mkdir -p "$U/audit/locks" "$U/audit/backups"; chmod 500 "$U/audit/backups"
    HIMMEL_CONFIG_AUDIT_ENV_FILE="$U/no.env" ulock pre "$uf" --script test >/dev/null 2>&1
    eq "19p control: pre itself fails on this fixture" 1 "$?"
    out=$(upd protected 2>&1); eq "19p a protected update with no backup exits 1" 1 "$?"
    eq "19p and changes nothing" "$before" "$(cat "$uf")"
    eq "19p and releases the lock" "" "$(find "$U/audit/locks" -mindepth 1)"
    out=$(upd reports 2>&1); eq "19q an unprotected update with no backup still writes" 0 "$?"
    has "19q with a WARN" "WARN" "$out"
    eq "19q and the value landed" utc "$(jq -r '.reports.report_day' "$uf")"
    chmod 700 "$U/audit/backups"; unset HIMMEL_CONFIG_AUDIT_DIR
else
    echo "SKIP 19p/19q running as root"
fi

policy_dir_of() { bash -c '. "$1" && _himmel_policy_dir' _ "$HERE/load-dotenv.sh"; }
node_path_of() { node "$HERE/policy-home.cjs" path; }
account=$(HIMMEL_POLICY_FOLLOWS_HOME='' policy_dir_of)
eq "17 without the seam both readers name the account's directory" "$account/config.json" "$(HIMMEL_POLICY_FOLLOWS_HOME='' node_path_of)"
eq "17 with the seam both readers name HOME's directory" "$(policy_dir_of)/config.json" "$(node_path_of)"
eq "17 control: the seam moved the directory" "$HOME/.himmel" "$(policy_dir_of)"

V="$TMP/scope"; R="$V/checkout"; mkdir -p "$R/scripts/lib" "$V/systmp"
cp "$HERE/config-audit.sh" "$HERE/config-audit.cjs" "$HERE/load-dotenv.sh" "$HERE/dir-lock.mjs" "$R/scripts/lib/"
[ ! -f "$HERE/env-copy-scope.cjs" ] || cp "$HERE/env-copy-scope.cjs" "$R/scripts/lib/"
env -u GIT_DIR -u GIT_WORK_TREE git init -q "$R"
printf 'FAKE_KEY=made-up\n' > "$R/.env"
cat > "$V/account.cjs" <<'JS'
const os = require('os');
const real = os.userInfo;
os.userInfo = (o) => {
  if (process.env.ACCT_HOME === 'unreadable') throw new Error('no account database');
  return Object.assign(real.call(os, o), { homedir: process.env.ACCT_HOME });
};
JS
v() {
    local h="$1" acct="$2"; shift 2
    ( cd "$R" && env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u HIMMEL_REPO -u HIMMEL_CONFIG_AUDIT_ENV_FILE \
        -u HIMMEL_CONFIG_AUDIT_DIR HOME="$h" HIMMEL_CONFIG_DIR="${VDIR:-$h/.himmel}" TMPDIR="${VTMP:-$V/systmp}" \
        ACCT_HOME="$acct" NODE_OPTIONS="--require=$V/account.cjs" "$@" )
}
src=$(v "$V/h" "$V/h" bash -c '. scripts/lib/config-audit.sh; _ca_env_file')
if ! [ "$src" -ef "$R/.env" ]; then
    echo "FAIL 20 the .env these rows would copy is not the made-up one; nothing was written"
    exit 1
fi
vhome() { mkdir -p "$1/.himmel"; printf '{"version":1}\n' > "$1/.himmel/config.json"; }
vpre() { v "$1" "$2" bash scripts/lib/config-audit.sh pre "${VDIR:-$1/.himmel}/config.json" --script test 2>"$V/err"; }
kept() { if cmp -s "$R/.env" "${VDIR:-$2/.himmel}/state/config-audit/backups/$3/.env"; then pass "$1"; else fail "$1"; fi; }
gone() { if [ -f "$2/.himmel/state/config-audit/backups/$3/manifest.json" ] && [ ! -e "$2/.himmel/state/config-audit/backups/$3/.env" ]; then pass "$1"; else fail "$1"; fi; }

H="$V/h-scratch"; vhome "$H"
bid=$(vpre "$H" "$V/account")
gone "20a a scratch home's backup holds no .env of a checkout outside it" "$H" "$bid"
has "20a the line names the variable" "set HIMMEL_CONFIG_AUDIT_ENV_FILE=" "$(cat "$V/err")"
lacks "20a the line prints no value" "made-up" "$(cat "$V/err")"
has "20a the manifest records it" '"env_left_out"' "$(cat "$H/.himmel/state/config-audit/backups/$bid/manifest.json")"
eq "20a the id is all that reaches stdout" "$bid" "$(vpre "$H" "$V/account")"
has "20a a reused backup says it again" ".env left out" "$(cat "$V/err")"
out=$(v "$H" "$V/account" bash scripts/lib/config-audit.sh restore "$bid" --yes 2>"$V/err"); rc=$?
eq "20b restore of such a backup succeeds" 0 "$rc"
has "20b restore of such a backup says it" ".env left out" "$(cat "$V/err")"
lacks "20b and not on stdout" ".env left out" "$out"
eq "20b the live .env stays" "FAKE_KEY=made-up" "$(cat "$R/.env")"
v "$H" "$V/account" bash scripts/lib/config-audit.sh watch >/dev/null 2>&1
out=$(v "$H" "$V/account" bash scripts/lib/config-audit.sh check 2>&1); rc=$?
eq "20c check finds no loss" 0 "$rc"
lacks "20c check reports no lost .env" "LOSS" "$out"
out=$(v "$H" "$V/account" bash -c ". scripts/lib/config-audit.sh; config_audit_pre '$H/.himmel/config.json' test" 2>&1)
has "20d config_audit_pre lets the line through" ".env left out" "$out"
out=$(v "$H" "$V/account" node -e 'require("./scripts/lib/config-audit.cjs").preStrict(process.argv[1], "test")' "$H/.himmel/config.json" 2>&1)
has "20d config-audit.cjs lets the line through" ".env left out" "$out"

H="$V/h-own"; vhome "$H"
bid=$(vpre "$H" "$H")
kept "20e the account's own home backs up a .env elsewhere on the disk" "$H" "$bid"
lacks "20e with no line" ".env left out" "$(cat "$V/err")"
printf 'OTHER=made-up\n' > "$R/.env"
v "$H" "$H" bash scripts/lib/config-audit.sh restore "$bid" --yes >/dev/null 2>&1
eq "20e and restores it" "FAKE_KEY=made-up" "$(cat "$R/.env")"
mkdir -p "$V/elsewhere"; printf '{"version":1}\n' > "$V/elsewhere/config.json"
bid=$(VDIR="$V/elsewhere" vpre "$H" "$H")
VDIR="$V/elsewhere" kept "20f another settings folder with the account's own home backs it up" "$H" "$bid"

H="$V/h-temp"; vhome "$H"
bid=$(VTMP="$V" vpre "$H" "$H")
gone "20g a backup folder in the temp folder holds no .env" "$H" "$bid"
H="$V/h-nodb"; vhome "$H"
bid=$(vpre "$H" unreadable)
kept "20h an unreadable account database keeps the full backup" "$H" "$bid"
H="$V/h-nodb-temp"; vhome "$H"
bid=$(VTMP="$V" vpre "$H" unreadable)
gone "20h unless the backup folder is in the temp folder" "$H" "$bid"
H="$V/h-named"; vhome "$H"
bid=$(v "$H" "$V/account" env HIMMEL_CONFIG_AUDIT_ENV_FILE="$R/.env" bash scripts/lib/config-audit.sh pre "$H/.himmel/config.json" --script test 2>/dev/null)
kept "20i a named .env is backed up in a scratch home" "$H" "$bid"
v "$H" "$V/account" bash scripts/lib/config-audit.sh restore "$bid" --yes >/dev/null 2>&1
eq "20i and a backup that holds a .env restores there" 0 "$?"
printf 'FAKE_KEY=made-later\n' > "$R/.env"
out=$(v "$H" "$V/account" bash scripts/lib/config-audit.sh restore "$bid" --yes 2>/dev/null); rc=$?
eq "20k a restore that would change a .env the undo backup left out is refused" 1 "$rc"
has "20k the refusal says why" "result=no-undo-backup" "$out"
has "20k and names the variable" "set HIMMEL_CONFIG_AUDIT_ENV_FILE=" "$out"
lacks "20k and prints no value" "made-" "$out"
eq "20k the live .env stays" "FAKE_KEY=made-later" "$(cat "$R/.env")"
v "$H" "$V/account" bash scripts/lib/config-audit.sh restore "$bid" --file config.json --yes >/dev/null 2>&1
eq "20k another file of that backup still restores" 0 "$?"
v "$H" "$V/account" env HIMMEL_CONFIG_AUDIT_ENV_FILE="$R/.env" bash scripts/lib/config-audit.sh restore "$bid" --yes >/dev/null 2>&1
eq "20k with the file named the restore goes through" "FAKE_KEY=made-up" "$(cat "$R/.env")"
if grep -rqF "made-later" "$H/.himmel/state/config-audit/backups"; then pass "20k and the undo backup holds the later value"; else fail "20k and the undo backup holds the later value"; fi
out=$(v "$H" "$V/account" env _CA_NOTE_FD=99 bash scripts/lib/config-audit.sh pre "$H/.himmel/config.json" --script note 2>/dev/null); rc=$?
eq "20l a note that cannot be written does not stop the backup" 0 "$rc"
vhome "$V"; bid=$(vpre "$V" "$V/account")
kept "20j a .env under the scratch HOME is backed up" "$V" "$bid"

real_after=$(real_marks)
eq "8 a fixture-HOME run never touches the real backups" "$real_before" "$real_after"

echo "config-audit: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
