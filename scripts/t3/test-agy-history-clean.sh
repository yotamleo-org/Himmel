#!/usr/bin/env bash
# Suite for scripts/t3/agy-history-clean.sh, on synthetic Antigravity provider homes only.
# Promise: a dry run that deletes anything, a real run that removes a young, recent or live item, or a schedule that is on without being asked, breaks one of these cases.
# shellcheck disable=SC2015  # `A && pass || fail`: pass() cannot fail
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
TOOL="$HERE/agy-history-clean.sh"
. "$HERE/../lib/himmel-tmp.sh" || exit 1
failures=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures+1)); }
check() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (got '$2', want '$3')"; fi; }
yn() { [ -e "$1" ] && echo yes || echo no; }

ROOT="$(himmel_tmp_root)" || exit 1
mkdir -p "$ROOT" || exit 1
WORK="$(mktemp -d "$ROOT/test-agy-history-clean.XXXXXX")" || exit 1
trap 'rm -rf "$WORK"' EXIT
export HIMMEL_TMP_ROOT="$ROOT"

NOW="$(date +%s)"
age_touch() {
    local d="$1" ts
    shift
    ts="$((NOW - d * 86400))"
    touch -d "@$ts" "$@" 2>/dev/null || touch -t "$(date -r "$ts" +%Y%m%d%H%M.%S)" "$@"
}
listing() { (cd "$1" && find . -print | LC_ALL=C sort | while IFS= read -r p; do printf '%s %s\n' "$p" "$(stat -c %Y "$p" 2>/dev/null || stat -f %m "$p")"; done); }

conv() {
    local h="$1/antigravity-acp" id="$2" d="$3"
    mkdir -p "$h/conversations" "$h/brain/$id/.system_generated/logs"
    printf 'db-%s\n' "$id" > "$h/conversations/$id.db"
    printf 'wal-%s\n' "$id" > "$h/conversations/$id.db-wal"
    printf 'artifact-%s\n' "$id" > "$h/brain/$id/task.md"
    printf 'log-%s\n' "$id" > "$h/brain/$id/.system_generated/logs/transcript.jsonl"
    age_touch "$d" "$h/conversations/$id.db" "$h/conversations/$id.db-wal" "$h/brain/$id/task.md" "$h/brain/$id/.system_generated/logs/transcript.jsonl" "$h/brain/$id/.system_generated/logs" "$h/brain/$id/.system_generated" "$h/brain/$id"
}

build() {
    local h="$1/h1"
    rm -rf "$1"
    mkdir -p "$h"
    conv "$h" old-a 270
    conv "$h" old-b 240
    conv "$h" old-live 250
    conv "$h" mid-keep 225
    conv "$h" new-a 3
    conv "$h" new-b 1
    mkdir -p "$h/antigravity-acp/brain/orphan-old/.system_generated"
    printf 'x\n' > "$h/antigravity-acp/brain/orphan-old/.system_generated/step.json"
    printf 'keep-me\n' > "$h/antigravity-acp/brain/orphan-old/notes.md"
    age_touch 260 "$h/antigravity-acp/brain/orphan-old/.system_generated/step.json" "$h/antigravity-acp/brain/orphan-old/notes.md" "$h/antigravity-acp/brain/orphan-old/.system_generated" "$h/antigravity-acp/brain/orphan-old"
    mkdir -p "$1/h2"
    conv "$1/h2" young-1 2
}

HOMES="$WORK/homes"
SHIM="$WORK/shim"
mkdir -p "$SHIM"
cat > "$SHIM/ps" <<'EOF'
#!/usr/bin/env bash
printf '/usr/bin/bash\nagy --conversation old-live --print hi\n'
EOF
chmod +x "$SHIM/ps"
export AGYCLEAN_PROVIDERS_DIR="$HOMES"
export AGYCLEAN_PS="$SHIM/ps" HIMMEL_TEST_FIXTURE=1 AGYCLEAN_ROOT="$WORK/primary"
export HOME="$WORK/fakehome"
mkdir -p "$HOME"

echo "1. the default run is a dry run"
build "$HOMES"
before="$(listing "$HOMES")"
out="$(bash "$TOOL" run --keep-recent 3 2>&1)"; rc=$?
after="$(listing "$HOMES")"
check "dry run exits 0" "$rc" 0
check "dry run: before and after listing identical" "$after" "$before"
case "$out" in *"DRY RUN"*) pass "dry run says so" ;; *) fail "dry run says so: $out" ;; esac
for id in old-a old-b orphan-old; do
    grep -Eq "^ +remove +[a-z]+ +$id " <<<"$out" && pass "dry run lists $id" || fail "dry run lists $id"
done
for id in new-a new-b mid-keep young-1; do
    grep -Eq "^ +remove +[a-z]+ +$id " <<<"$out" && fail "dry run lists young or recent $id as removable" || pass "dry run does not list $id as removable"
done
case "$out" in *"total"*"KiB"*) pass "dry run prints the total size" ;; *) fail "dry run prints the total size: $out" ;; esac

for flags in "--dry-run" "--apply --copy-confirmed --dry-run" "--dry-run --copy-confirmed --apply"; do
    read -ra opts <<< "$flags"
    out="$(bash "$TOOL" run --keep-recent 0 "${opts[@]}")"
    check "$flags exits successfully" "$?" 0
    [[ $out == *"DRY RUN"* ]] || fail "$flags missing preview"
    check "$flags preserves every entry" "$(listing "$HOMES")" "$before"
done

echo "2. a real run needs both flags"
build "$HOMES"
before="$(listing "$HOMES")"
bash "$TOOL" run --apply >/dev/null 2>&1; rc=$?
check "--apply alone exits 2" "$rc" 2
check "--apply alone deletes nothing" "$(listing "$HOMES")" "$before"
bash "$TOOL" run --copy-confirmed >/dev/null 2>&1; rc=$?
check "--copy-confirmed alone exits 0 as a dry run" "$rc" 0
check "--copy-confirmed alone deletes nothing" "$(listing "$HOMES")" "$before"

echo "3. the real run removes only old items, keeps the newest N and a live one"
build "$HOMES"
h="$HOMES/h1/antigravity-acp"
out="$(bash "$TOOL" run --apply --copy-confirmed --older-than 180 --keep-recent 3 2>&1)"; rc=$?
check "real run exits 0" "$rc" 0
check "old-a database removed" "$(yn "$h/conversations/old-a.db")" no
check "old-a write-ahead file removed" "$(yn "$h/conversations/old-a.db-wal")" no
check "old-a work folder log removed" "$(yn "$h/brain/old-a/.system_generated")" no
check "old-a user-facing artifact kept" "$(yn "$h/brain/old-a/task.md")" yes
check "old-b database removed" "$(yn "$h/conversations/old-b.db")" no
check "orphan work folder log removed" "$(yn "$h/brain/orphan-old/.system_generated")" no
check "orphan work folder artifact kept" "$(yn "$h/brain/orphan-old/notes.md")" yes
check "the live conversation database stays" "$(yn "$h/conversations/old-live.db")" yes
check "the live conversation work folder stays" "$(yn "$h/brain/old-live/.system_generated/logs/transcript.jsonl")" yes
check "mid-keep (225 days, within the newest 3 after the live one) database stays" "$(yn "$h/conversations/mid-keep.db")" yes
check "new-a database stays" "$(yn "$h/conversations/new-a.db")" yes
check "new-b database stays" "$(yn "$h/conversations/new-b.db")" yes
check "new-b work folder stays" "$(yn "$h/brain/new-b/.system_generated/logs/transcript.jsonl")" yes
check "the young second home is untouched" "$(yn "$HOMES/h2/antigravity-acp/conversations/young-1.db")" yes
case "$out" in *"live"*"old-live"*) pass "the live skip is reported" ;; *) fail "the live skip is reported: $out" ;; esac

echo "4. keep-recent keeps an old conversation"
build "$HOMES"
h="$HOMES/h1/antigravity-acp"
bash "$TOOL" run --apply --copy-confirmed --older-than 180 --keep-recent 5 >/dev/null 2>&1
check "keep-recent 5 keeps old-b (5th newest of 6)" "$(yn "$h/conversations/old-b.db")" yes
check "keep-recent 5 still removes old-a (oldest)" "$(yn "$h/conversations/old-a.db")" no

echo "5. a symlinked item is skipped and its target kept"
build "$HOMES"
h="$HOMES/h1/antigravity-acp"
mkdir -p "$WORK/outside"
printf 'precious\n' > "$WORK/outside/data"
rm -rf "$h/brain/orphan-old"
ln -s "$WORK/outside" "$h/brain/orphan-old"
bash "$TOOL" run --apply --copy-confirmed --older-than 180 --keep-recent 1 >/dev/null 2>&1
check "symlink skip succeeds" "$?" 0
[ -L "$h/brain/orphan-old" ] || fail "link removed"
check "the symlink target is intact" "$(cat "$WORK/outside/data" 2>/dev/null)" precious

apply_all() { bash "$TOOL" run --apply --copy-confirmed --keep-recent 0 >/dev/null 2>&1; }
build "$HOMES"
log="$h/brain/old-a/.system_generated/logs/transcript.jsonl"
printf 'fresh work\n' >> "$log"
out="$(bash "$TOOL" run --keep-recent 0)" || fail "fresh work preview"
[[ $out != *old-a* ]] || fail "preview would remove fresh work"
apply_all || fail "fresh work apply"
check "fresh nested work protects a 270-day-old database" "$(yn "$h/conversations/old-a.db")" yes
check "fresh work protects the WAL" "$(yn "$h/conversations/old-a.db-wal")" yes
check "fresh nested work survives apply" "$(tail -1 "$log" 2>/dev/null)" "fresh work"
check "unrelated old database still removed" "$(yn "$h/conversations/old-b.db")" no

build "$HOMES"
age_touch 215 "$log"
out="$(bash "$TOOL" run --keep-recent 0)" || fail "work age preview"
[[ $out == *"old-a  "*'  215d'* ]] || fail "preview uses newest work timestamp"
bash "$TOOL" run --apply --copy-confirmed --keep-recent 3 >/dev/null || fail "work age ranking"
check "newest work counts toward keep-recent" "$(yn "$h/conversations/old-a.db")" yes

build "$HOMES"
mv "$h/brain" "$WORK/external"
ln -s "$WORK/external" "$h/brain"
apply_all || fail "linked brain root"
check "linked brain contents kept" "$(yn "$WORK/external/old-a/.system_generated")" yes
build "$HOMES"
before="$(listing "$HOMES")"
AGYCLEAN_PS=/bin/false apply_all
check "failed process inventory stops cleanup" "$?" 1
check "failed ps preserves inventory" "$(listing "$HOMES")" "$before"
AGYCLEAN_PS=/bin/true apply_all
check "empty process inventory stops cleanup" "$?" 1
check "empty ps preserves inventory" "$(listing "$HOMES")" "$before"
build "$HOMES"
cat > "$SHIM/resume" <<'EOF'
#!/usr/bin/env bash
echo /usr/bin/bash
if [ -e "$HOME/checked" ]; then echo "agy old-a"; fi
touch "$HOME/checked"
EOF
chmod +x "$SHIM/resume"
AGYCLEAN_PS="$SHIM/resume" apply_all || fail "resume check"
check "resumed database stays" "$(yn "$h/conversations/old-a.db")" yes
check "resumed work stays" "$(yn "$h/brain/old-a/.system_generated")" yes
build "$HOMES"
before="$(listing "$HOMES")"
for dir in "$HOMES" "$HOMES/h2" "$h" "$h/conversations" \
    "$HOMES/h2/antigravity-acp/brain/young-1/.system_generated/logs"; do
    chmod 000 "$dir"
    out="$(bash "$TOOL" run 2>&1)"
    check "incomplete preview fails for $dir" "$?" 1
    [[ $out == *"cannot inventory "* && $out == *"$dir"* ]] || fail "missing inventory error for $dir"
    apply_all
    check "incomplete inventory blocks apply for $dir" "$?" 1
    chmod 700 "$dir"
    check "unreadable inventory preserves work" "$(listing "$HOMES")" "$before"
done
rm -rf "$HOMES"
conv "$HOMES/h1" old-a 270
cat > "$SHIM/writer" <<'EOF'
#!/usr/bin/env bash
echo /usr/bin/bash
if [ -e "$HOME/scanned" ]; then
    printf 'resumed work\n' >> "$WORK_LOG"
fi
touch "$HOME/scanned"
EOF
chmod +x "$SHIM/writer"
AGYCLEAN_PS="$SHIM/writer" WORK_LOG="$log" apply_all || fail "work changed during live check"
check "database survives a write during process inspection" "$(yn "$h/conversations/old-a.db")" yes
check "new work survives process inspection" "$(tail -1 "$log" 2>/dev/null)" "resumed work"

build "$HOMES"
touch "$WORK/precious"
age_touch 270 "$h/brain/old-a/"$'line\nprecious' "$h/brain/old-a"
(cd "$WORK" && apply_all) || fail "newline cleanup"
check "newline stays one operand" "$(yn "$WORK/precious")" yes
check "newline entry removed" "$(yn "$h/brain/old-a/"$'line\nprecious')" no

rm -rf "$HOMES"
id="agy-long-$$"
conv "$HOMES/h1" "$id" 270
printf -v padding '%0120d' 0
(exec -a "$padding-$id" sleep 120) &
live_pid=$!
AGYCLEAN_PS="" COLUMNS=80 apply_all || fail "real process scan at 80 columns"
kill "$live_pid" || fail "long-argument process exited early"
wait "$live_pid" 2>/dev/null || true
check "live id beyond column 80 protects its database" "$(yn "$h/conversations/$id.db")" yes

rm -rf "$HOMES"
conv "$HOMES/h1" keep-179 179
conv "$HOMES/h1" take-181 181
before="$(listing "$HOMES")"
out="$(bash "$TOOL" run --keep-recent 0)" || fail "180 day preview"
[[ $out == *take-181* && $out != *keep-179* ]] && pass "the default age is 180 days" || fail "the default age is 180 days: $out"
out="$(bash "$TOOL" run --older-than 30 --keep-recent 0)"
check "a preview below 180 days is allowed" "$?" 0
[[ $out == *keep-179* ]] && pass "that preview uses the age it was given" || fail "that preview uses the age it was given: $out"
bash "$TOOL" run --apply --copy-confirmed --older-than 179 --keep-recent 0 >/dev/null 2>&1
check "a real run below 180 days exits 2" "$?" 2
check "that refusal deletes nothing" "$(listing "$HOMES")" "$before"
apply_all || fail "180 day apply"
check "a 179-day-old conversation stays" "$(yn "$h/conversations/keep-179.db")" yes
check "a 181-day-old conversation goes" "$(yn "$h/conversations/take-181.db")" no

echo "6. an empty or missing provider folder is not an error"
rm -rf "$HOMES"
bash "$TOOL" run >/dev/null 2>&1; rc=$?
check "no homes: exit 0" "$rc" 0

echo "7. bad arguments"
bash "$TOOL" run --older-than 0 >/dev/null 2>&1; check "--older-than 0 exits 2" "$?" 2
bash "$TOOL" run --older-than abc >/dev/null 2>&1; check "--older-than abc exits 2" "$?" 2
bash "$TOOL" run --keep-recent -1 >/dev/null 2>&1; check "--keep-recent -1 exits 2" "$?" 2
bash "$TOOL" bogus >/dev/null 2>&1; check "an unknown subcommand exits 2" "$?" 2

echo "8. the schedule is off until armed"
export XDG_CONFIG_HOME="$WORK/config" T3CODE_HOME="$WORK/custom-t3"
unset AGYCLEAN_PROVIDERS_DIR AGYCLEAN_UNIT_DIR
UNITS="$XDG_CONFIG_HOME/systemd/user"
LOG="$WORK/sc.log"
cat > "$SHIM/systemctl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$SC_LOG"
case "$*" in *show-environment*) exit 0 ;; *is-enabled*) [ -f "$SC_STATE" ] ;; *"enable --now"*) : > "$SC_STATE" ;; *"disable --now"*) rm -f "$SC_STATE" ;; esac
EOF
chmod +x "$SHIM/systemctl"
export SC_LOG="$LOG" SC_STATE="$WORK/sc.enabled"
export AGYCLEAN_SYSTEMCTL="$SHIM/systemctl"
out="$(bash "$TOOL" status 2>&1)"; check "status before arming says not armed" "${out%% *}" "not"
bash "$TOOL" arm >/dev/null 2>&1
check "missing primary script refused" "$?" 2
check "missing primary writes nothing" "$(yn "$UNITS")" no
mkdir -p "$AGYCLEAN_ROOT/scripts/t3"
cp "$TOOL" "$AGYCLEAN_ROOT/scripts/t3/"
bash "$TOOL" arm --dry-run >/dev/null 2>&1; check "arm --dry-run exits 0" "$?" 0
check "arm --dry-run writes no unit" "$(yn "$UNITS")" no
check "arm --dry-run enables nothing" "$(yn "$SC_STATE")" no
bash "$TOOL" arm --apply >/dev/null 2>&1; check "arm --apply without --copy-confirmed exits 2" "$?" 2
check "that refusal wrote no unit" "$(yn "$UNITS")" no
bash "$TOOL" arm >/dev/null 2>&1; check "arm exits 0" "$?" 0
svc="$(cat "$UNITS/himmel-agy-history-clean.service" 2>/dev/null)"
case "$svc" in *"agy-history-clean.sh run"*) pass "the service runs the job" ;; *) fail "the service runs the job: $svc" ;; esac
case "$(printf '%s\n' "$svc" | grep '^ExecStart=')" in *"--apply"*) fail "a plain arm schedules a deleting run" ;; *) pass "a plain arm schedules a dry run only" ;; esac
case "$svc" in *"@"*) fail "an unrendered placeholder is left: $svc" ;; *) pass "no placeholder is left" ;; esac
check "arm enabled the timer" "$(yn "$SC_STATE")" yes
out="$(bash "$TOOL" status 2>&1)"; check "status after arming says ARMED" "${out%% *}" "ARMED"
[[ $svc == *"Environment=AGYCLEAN_PROVIDERS_DIR=$T3CODE_HOME/userdata/providers/antigravity"* ]] || fail "custom provider path absent"
bash "$TOOL" arm --apply --copy-confirmed >/dev/null 2>&1
check "persistent confirmation refused" "$?" 2
bash "$TOOL" disarm --dry-run >/dev/null 2>&1 || fail "disarm preview"
check "preview and refused arm preserve XDG unit" "$(cat "$UNITS/himmel-agy-history-clean.service")" "$svc"
check "preview leaves timer enabled" "$(yn "$SC_STATE")" yes
bash "$TOOL" disarm >/dev/null 2>&1; check "disarm exits 0" "$?" 0
check "disarm removes the service unit" "$(yn "$UNITS/himmel-agy-history-clean.service")" no
check "disarm removes the timer unit" "$(yn "$UNITS/himmel-agy-history-clean.timer")" no
check "disarm disables the timer" "$(yn "$SC_STATE")" no

echo "9. the script never names another harness's store"
check "no Codex, Claude or Gemini store path in the script" "$(grep -c -E '\.codex|\.claude|\.gemini' "$TOOL" 2>/dev/null)" 0

echo
if [ "$failures" -eq 0 ]; then echo "ALL PASS"; exit 0; fi
echo "$failures FAILED"
exit 1
