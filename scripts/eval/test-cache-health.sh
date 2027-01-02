#!/usr/bin/env bash
# test-cache-health.sh - suite for cache-health.py + cache-health-cadence.sh; hermetic, never arms anything on the real station or calls a model.
# shellcheck disable=SC2015  # `A && pass || fail`: pass always succeeds
set -uo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
PY="${CH_PY:-$DIR/cache-health.py}"
CAD="$DIR/cache-health-cadence.sh"
PASSED=0; FAILED=0
pass() { echo "PASS $1"; PASSED=$((PASSED + 1)); }
fail() { echo "FAIL $1"; FAILED=$((FAILED + 1)); }
check() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (want '$2', got '$3')"; fi; }
has() { if grep -qF -- "$2" "$3" 2>/dev/null; then pass "$1"; else fail "$1 (no '$2' in $3)"; fi; }
hasnt() { [ -r "$3" ] || { fail "$1 (cannot read $3)"; return; }; grep -qF -- "$2" "$3"; case $? in 0) fail "$1 ('$2' present in $3)";; 1) pass "$1";; *) fail "$1 (grep error on $3)";; esac; }

W="$(mktemp -d "${TMPDIR:-/tmp}/cache-health.XXXXXX")" || exit 1
trap 'rm -rf "$W"' EXIT
export HOME="$W/home"; mkdir -p "$HOME"
NOW=1760000000

set_fixture_mtime() {
    python3 -I -c 'import os, sys; t = int(sys.argv[1]); os.utime(sys.argv[2], (t, t))' "$1" "$2" ||
        fail "cannot set the fixture timestamp for $2"
}

cat > "$W/gen.py" <<'PY'
import json, os, sys, datetime
_dump = json.dumps
json.dumps = lambda o: _dump(o, separators=(",", ":"))  # compact, as Claude Code writes it
root, now, rd, cr = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4])
extra = sys.argv[5] if len(sys.argv) > 5 else ""
os.makedirs(root, exist_ok=True)
def iso(t): return datetime.datetime.fromtimestamp(t, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z")
def turn(i, t, rd_, cr_, inp=2):
    return json.dumps({"type": "assistant", "uuid": "u%d" % i, "timestamp": iso(t), "message": {
        "model": "claude-haiku-5-5", "id": "msg_%d_%d" % (i, t), "role": "assistant",
        "usage": {"input_tokens": inp, "cache_creation_input_tokens": cr_, "cache_read_input_tokens": rd_,
                  "output_tokens": 5, "cache_creation": {"ephemeral_1h_input_tokens": cr_, "ephemeral_5m_input_tokens": 0}}}})
def session(name, title, turns, comps=()):
    with open(os.path.join(root, name + ".jsonl"), "w") as f:
        f.write(json.dumps({"type": "custom-title", "customTitle": title}) + "\n")
        for i, (t, r, c) in enumerate(turns):
            f.write(turn(i, t, r, c) + "\n")
            f.write(turn(i, t, r, c) + "\n")  # duplicate row: must be deduped by message id
        for t in comps:
            f.write(json.dumps({"type": "system", "subtype": "compact_boundary", "timestamp": iso(t)}) + "\n")
    os.utime(os.path.join(root, name + ".jsonl"), (now, now))
H = 3600
base = [(now - 48 * H - k * H, 980000, 20000) for k in range(6)]
steady = [(now - 2 * H - k * H, 980000, 20000) for k in range(6)]
recent_worker = [] if extra == "legsilent" else [(now - 2 * H - k * H, rd, cr) for k in range(6)]
session("c1", "HIMMEL-nextleg-chief", base + steady)
session("l1", "ACME-5-foo-N12", base + recent_worker, comps=[now - H] * (9 if extra == "compactions" else 1))
if extra == "lowsession":
    session("l2", "ACME-6-bar-N13", [(now - 3 * H - k * H, 850000, 150000) for k in range(2)])
PY
R="$W/proj"
STATE="$W/state"
SEND="$W/send.sh"
cat > "$SEND" <<'SH'
#!/usr/bin/env bash
printf '%s\n--\n' "$1" >> "$STUB_DIR/sent"
exit "$(cat "$STUB_DIR/send.rc" 2>/dev/null || echo 0)"
SH
chmod +x "$SEND"; export STUB_DIR="$W"
run() { python3 -I "$PY" check --root "$R" --state-dir "$STATE" --now "$NOW" --notify-cmd "$SEND" "$@" >"$W/run.out" 2>&1; }
sends() { grep -c '^--$' "$W/sent" 2>/dev/null || echo 0; }

python3 -I "$W/gen.py" "$R" "$NOW" 980000 20000
run; check "steady run exits 0" 0 $?
check "no-crossing sends nothing" 0 "$(sends)"
[ -f "$STATE/metrics.json" ] && pass "metrics.json written" || fail "no metrics.json"
python3 -I -c '
import json,sys
m=json.load(open(sys.argv[1]))
l=m["roles"]["worker"]
ok = m["schema"]==1 and set(m["roles"])=={"console","worker","subagent","bridge","other"} and l["sessions"]==1 and l["tokens"]==6000012 and l["hit_pct"]==98.0 and l["baseline_hit_pct"]==98.0 and l["compactions"]==1
sys.exit(0 if ok else 1)' "$STATE/metrics.json" && pass "metrics schema + deduped per-role numbers" || fail "metrics.json content wrong"
[ "$(( $(wc -l < "$STATE/history.jsonl") ))" = 1 ] && pass "history has one row" || fail "history rows"

sed -e 's/"type":"assistant"/"type":"assistant","forkedFrom":{"sessionId":"l1"}/' -e 's/N12/N14/' "$R/l1.jsonl" > "$R/fork.jsonl"
set_fixture_mtime "$NOW" "$R/fork.jsonl"
python3 -I "$PY" check --root "$R" --state-dir "$STATE" --now "$NOW" --dry-run > "$W/fork.json" 2>/dev/null
check "a request copied into a forked session counts once" "1 6000012 12000024" "$(jq -r '"\(.roles.worker.sessions) \(.roles.worker.tokens) \(.overall.tokens)"' "$W/fork.json")"
rm -f "$R/fork.jsonl"

rm -f "$W/sent"
python3 -I "$W/gen.py" "$R" "$NOW" 900000 100000
run; check "crossing run exits 0" 0 $?
check "crossing sends exactly one message" 1 "$(sends)"
has "alert names the role" "worker hit rate 90.0%" "$W/sent"
has "alert names the baseline" "98.0% baseline" "$W/sent"
has "active state holds the crossing" "role-drop:worker" "$STATE/alert-state.json"

rm -f "$W/sent"
run
check "still-crossed run sends nothing" 0 "$(sends)"

python3 -I "$W/gen.py" "$R" "$NOW" 980000 20000
run
check "recovery sends exactly one message" 1 "$(sends)"
has "recovery message" "cache-health RECOVERED: role-drop worker" "$W/sent"
rm -f "$W/sent"
run
check "after recovery nothing repeats" 0 "$(sends)"

python3 -I "$W/gen.py" "$R" "$NOW" 900000 100000
run; rm -f "$W/sent"
python3 -I "$W/gen.py" "$R" "$NOW" 955000 45000
run
check "inside the clear margin: no recovery yet" 0 "$(sends)"
has "still active inside the margin" "role-drop:worker" "$STATE/alert-state.json"

rm -rf "$STATE" "$W/sent"
python3 -I "$W/gen.py" "$R" "$NOW" 900000 100000
echo 1 > "$W/send.rc"
run; check "failed send exits non-zero" 3 $?
check "failed send tried once" 1 "$(sends)"
hasnt "failed send is not recorded as active" "role-drop:worker" "$STATE/alert-state.json"
rm -f "$W/send.rc" "$W/sent"
run
check "retry after the failure delivers" 1 "$(sends)"

python3 -I "$PY" check --root "$W/no-such-root" --state-dir "$STATE" --now "$NOW" --notify-cmd "$SEND" >"$W/run.out" 2>&1
check "missing root exits 2" 2 $?
has "missing root names the path" "transcript root not found" "$W/run.out"
has "missing root leaves the active alert alone" "role-drop:worker" "$STATE/alert-state.json"

python3 -I "$PY" check --root "$R" --state-dir "$STATE" --now "$NOW" >"$W/run.out" 2>&1
check "check without --notify-cmd exits 2" 2 $?
has "check without --notify-cmd says why" "needs --notify-cmd" "$W/run.out"
echo '{}' >> "$R/l1.jsonl"; chmod 000 "$R/l1.jsonl"
python3 -I "$PY" check --root "$R" --state-dir "$STATE" --now "$NOW" --notify-cmd "$SEND" >"$W/run.out" 2>&1
rc=$?; chmod 644 "$R/l1.jsonl"
if [ "$(id -u)" = 0 ]; then pass "unreadable transcript (skipped as root)"; else check "unreadable transcript exits 2" 2 "$rc"; fi
python3 -I -c '
import fcntl, subprocess, sys
f = open(sys.argv[1] + "/lock", "w"); fcntl.flock(f, fcntl.LOCK_EX)
r = subprocess.run(["python3", "-I", sys.argv[2], "check", "--root", sys.argv[3], "--state-dir", sys.argv[1], "--now", sys.argv[4], "--notify-cmd", sys.argv[5]], capture_output=True, text=True)
sys.exit(0 if r.returncode == 0 and "holds the lock" in r.stderr else 1)' "$STATE" "$PY" "$R" "$NOW" "$SEND" && pass "a held lock skips the run" || fail "lock not honoured"
cat > "$W/badlock.py" <<'PY'
import fcntl, sys
def bad(*a): raise OSError(9, "Bad file descriptor")
fcntl.flock = bad
import runpy
sys.argv = sys.argv[1:]
runpy.run_path(sys.argv[0], run_name="__main__")
PY
python3 -I "$W/badlock.py" "$PY" check --root "$R" --state-dir "$STATE" --now "$NOW" --notify-cmd "$SEND" >"$W/run.out" 2>&1
check "a lock call that fails exits 2" 2 $?
has "a lock call that fails is reported" "cannot take the lock: [Errno 9]" "$W/run.out"
hasnt "a lock call that fails is not read as another check" "another check" "$W/run.out"
mkdir -p "$W/broken/lock"
python3 -I "$PY" check --root "$R" --state-dir "$W/broken" --notify-cmd "$SEND" >"$W/run.out" 2>&1
check "an unopenable lock exits 2" 2 $?
has "a broken lock path is reported" "$W/broken/lock" "$W/run.out"
hasnt "the lock error is handled" "Traceback" "$W/run.out"
rm -rf "$W/dry-state"
python3 -I "$PY" check --root "$R" --state-dir "$W/dry-state" --now "$NOW" --dry-run >"$W/run.out" 2>&1
[ ! -e "$W/dry-state" ] && pass "dry run creates no state directory" || fail "dry run created the state directory"

C="$W/cproj"; CS="$W/cache-state"
crun() { python3 -I "$PY" check --root "$C" --state-dir "$CS" --now "$NOW" --notify-cmd "$SEND" >"$W/run.out" 2>&1; }
worker_tokens() { python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["roles"]["worker"]["tokens"])' "$CS/metrics.json"; }
python3 -I "$W/gen.py" "$C" "$NOW" 980000 20000
crun; cp "$CS/metrics.json" "$W/full.json"
has "first run reads every transcript" "read 2 of 2 transcripts" "$W/run.out"
chmod 000 "$C"/*.jsonl
crun; check "second run on unchanged files exits 0 without opening them" 0 $?
chmod 644 "$C"/*.jsonl
has "second run reads nothing" "read 0 of 2 transcripts (0 bytes)" "$W/run.out"
cmp -s "$W/full.json" "$CS/metrics.json" && pass "cached report equals the full-read report" || fail "cached report differs"
cp "$CS/cache.json" "$W/cache.before"
python3 -I "$PY" check --root "$C" --state-dir "$CS" --now "$NOW" --dry-run >"$W/run.out" 2>&1
has "dry run uses the cache" "read 0 of 2 transcripts" "$W/run.out"
cmp -s "$W/cache.before" "$CS/cache.json" && pass "dry run leaves the cache alone" || fail "dry run wrote the cache"
cat > "$W/newdev.py" <<'PY'
import os, runpy, sys, types
_stat = os.stat
def stat(*a, **k):
    st = _stat(*a, **k)
    d = {n: getattr(st, n) for n in dir(st) if n.startswith("st_")}
    d["st_dev"] += 1
    return types.SimpleNamespace(**d)
os.stat = stat
sys.argv = sys.argv[1:]
runpy.run_path(sys.argv[0], run_name="__main__")
PY
python3 -I "$W/newdev.py" "$PY" check --root "$C" --state-dir "$CS" --now "$NOW" --dry-run >"$W/run.out" 2>&1
check "a new device number after a reboot exits 0" 0 $?
has "a new device number after a reboot reads nothing" "read 0 of 2 transcripts" "$W/run.out"
cat > "$W/vanish.py" <<'PY'
import os, runpy, sys
_scandir = os.scandir
def scandir(path="."):
    if str(path).endswith("/gone"):
        raise FileNotFoundError(2, "No such file or directory", path)
    return _scandir(path)
os.scandir = scandir
sys.argv = sys.argv[1:]
runpy.run_path(sys.argv[0], run_name="__main__")
PY
mkdir "$C/gone" || fail "cannot create the folder that is to vanish"
python3 -I "$W/vanish.py" "$PY" check --root "$C" --state-dir "$CS" --now "$NOW" --dry-run >"$W/run.out" 2>&1
check "a folder that vanishes during the walk is dropped" 0 $?
rmdir "$C/gone"
echo 'not json{' > "$CS/cache.json"
crun; check "corrupt cache exits 0" 0 $?
has "corrupt cache means a full read" "read 2 of 2 transcripts" "$W/run.out"
cmp -s "$W/full.json" "$CS/metrics.json" && pass "report after a corrupt cache is the same" || fail "report differs after a corrupt cache"
python3 -I -c 'print("[" * 200000)' > "$CS/cache.json"
crun; check "deeply nested cache exits 0" 0 $?
has "deeply nested cache means a full read" "read 2 of 2 transcripts" "$W/run.out"
grep '"usage"' "$C/l1.jsonl" | tail -n 1 | sed 's/msg_/new_/' > "$W/more"; cat "$W/more" >> "$C/l1.jsonl"
set_fixture_mtime "$NOW" "$C/l1.jsonl"
crun
has "only the appended file is re-read" "read 1 of 2 transcripts" "$W/run.out"
check "the appended turn reaches the report" 7000014 "$(worker_tokens)"
set_fixture_mtime "$((NOW + 1))" "$C/l1.jsonl"
crun
has "a new date alone re-reads the file" "read 1 of 2 transcripts" "$W/run.out"
sed 's/980000/970000/g' "$C/l1.jsonl" > "$W/swap"; touch -r "$C/l1.jsonl" "$W/swap"; mv "$W/swap" "$C/l1.jsonl"
crun
has "a replaced file of the same size and date is re-read" "read 1 of 2 transcripts" "$W/run.out"
check "the replacement reaches the report" 6930014 "$(worker_tokens)"
cp "$CS/metrics.json" "$W/full.json"
cat > "$W/spoil.py" <<'PY'
import json, sys
c = json.load(open(sys.argv[1]))
for row in c["files"].values():
    exec(sys.argv[2])
json.dump(c, open(sys.argv[1], "w"))
PY
for bad in 'row[-4] = "bad\x00title"' 'row[-2][0][0] = 10**400' 'row[-2][0][1] = 10**400' 'row[-1] = [10**400]' 'row[-2] = None' 'row[-2] = [[1]]' 'row[-2][0][1] = "x"' 'row[-2][0][2] = float("inf")' 'row[-1] = None' 'row[-1] = ["x"]' 'row[-3] = "nobody"' 'row[-4] = 7'; do
    python3 -I "$W/spoil.py" "$CS/cache.json" "$bad"
    crun; check "malformed entry ($bad) exits 0" 0 $?
    has "malformed entry ($bad) is read again" "read 2 of 2 transcripts" "$W/run.out"
    cmp -s "$W/full.json" "$CS/metrics.json" && pass "malformed entry ($bad) keeps the report" || fail "report differs after '$bad'"
done
set_fixture_mtime "$((NOW - 40 * 86400))" "$C/c1.jsonl"
rm "$C/l1.jsonl"
crun
check "a deleted file leaves the report" 0 "$(worker_tokens)"
hasnt "cache drops the deleted file" "l1.jsonl" "$CS/cache.json"
hasnt "cache drops the file that left the window" "c1.jsonl" "$CS/cache.json"
P="$W/pre1970"; python3 -I "$W/gen.py" "$P" "$NOW" 980000 20000
grep '"usage"' "$P/l1.jsonl" | tail -n 1 | sed 's/"timestamp":"[^"]*"/"timestamp":"1969-12-31T23:59:59.000Z"/; s/msg_/old_/' > "$W/old"; cat "$W/old" >> "$P/l1.jsonl"
set_fixture_mtime "$NOW" "$P/l1.jsonl"
C="$P" CS="$W/pre-state"; crun; crun
has "a pre-1970 timestamp stays a cache hit" "read 0 of 2 transcripts" "$W/run.out"

rm -f "$W/sent"
python3 -I "$W/gen.py" "$R" "$NOW" 980000 20000 legsilent
run
check "thin data sends no recovery" 0 "$(sends)"
has "thin data keeps the active alert" "role-drop:worker" "$STATE/alert-state.json"

mkdir -p "$R/locked"; cp "$R/c1.jsonl" "$R/locked/x.jsonl"; chmod 000 "$R/locked"
python3 -I "$PY" check --root "$R" --state-dir "$STATE" --now "$NOW" --notify-cmd "$SEND" >"$W/run.out" 2>&1
rc=$?; chmod 755 "$R/locked"
if [ "$(id -u)" = 0 ]; then pass "unreadable directory (skipped as root)"; else check "unreadable directory exits 2" 2 "$rc"; fi
rm -rf "$R/locked"

printf '%s\n' '{"type":"user","message":{"role":"user","content":[{"type":"text","text":"You are Telegram bridge session x"}]}}' > "$W/br.jsonl"
cat > "$W/role.py" <<'PY'
import importlib.util, sys
sp = importlib.util.spec_from_file_location("ch", sys.argv[1])
m = importlib.util.module_from_spec(sp); sp.loader.exec_module(m)
print(m.parse_session(sys.argv[2])[1])
PY
role="$(python3 -I "$W/role.py" "$PY" "$W/br.jsonl")"
check "array-form bridge greeting classifies as bridge" bridge "$role"

rm -rf "$STATE" "$W/sent" "$R"
python3 -I "$W/gen.py" "$R" "$NOW" 980000 20000 lowsession
run
has "session over 1M tokens under 90 % alerts" "session ACME-6-bar-N13: 85.0% hit" "$W/sent"
rm -rf "$STATE" "$W/sent" "$R"
python3 -I "$W/gen.py" "$R" "$NOW" 980000 20000 compactions
run
has "workers above the compaction limit alert" "workers average 9.0 compactions" "$W/sent"

rm -rf "$STATE" "$W/sent" "$R"
python3 -I "$W/gen.py" "$R" "$NOW" 900000 100000
run --dry-run
has "dry run prints the would-send" "DRY notify:" "$W/run.out"
[ ! -e "$W/sent" ] && [ ! -e "$STATE/metrics.json" ] && pass "dry run sends and writes nothing" || fail "dry run had side effects"

P="$W/primary"; mkdir -p "$P/scripts/eval" "$P/scripts/luna" "$P/scripts/lib"
git init -q "$P"
cp "$DIR/cache-health-cadence.sh" "$DIR/cache-health.py" "$P/scripts/eval/"
cp "$DIR/../cadence-cron.sh" "$P/scripts/cadence-cron.sh"
cp "$DIR/../luna/cadence-alert.sh" "$P/scripts/luna/"
cp "$DIR/../lib/crontab-locked-rmw.sh" "$DIR/../lib/prim.sh" "$P/scripts/lib/"
git -C "$P" add -A; git -C "$P" -c user.name=t -c user.email=t@t commit -q -m fixture
BR="$W/bridge"; mkdir -p "$BR/consoles"; : > "$BR/consoles/live-chief.md"
printf '#!/bin/sh\nexit 0\n' > "$W/sweep.sh"; chmod +x "$W/sweep.sh"
cat > "$W/sweep.sh" <<'SH'
#!/bin/sh
echo "slug=u__r__old-chief x age=900s status=OK"
echo "slug=u__r__live-chief x age=10s status=OK"
echo "slug=u__r__some-worker x age=5s status=OK"
SH
cat > "$W/tg.sh" <<'SH'
#!/bin/sh
printf '%s\n' "$1" >> "$STUB_DIR/tg"
printf '%s\n' "${HIMMEL_ALERT_KIND-unset}" > "$STUB_DIR/tg.kind"
SH
chmod +x "$W/tg.sh"
export BRIDGE_ROOT="$BR" CACHE_HEALTH_SWEEP_CMD="$W/sweep.sh" CACHE_HEALTH_TELEGRAM_CMD="$W/tg.sh"
export CACHE_HEALTH_STATE_DIR="$W/cstate" CACHE_HEALTH_ROOT="$R" CACHE_HEALTH_NOW="$NOW"
export CADENCE_ALERT_FILE="$W/alerts.log" CADENCE_ALERT_DEDUPE_DIR="$W/alert-sent" CADENCE_ALERT_SEND_CMD="$W/send.sh"
bash "$P/scripts/eval/cache-health-cadence.sh" run --repo "$P" >"$W/cad.out" 2>&1
check "cadence run exits 0" 0 $?
has "Telegram got the alert" "cache-health ALERT" "$W/tg"
check "the Telegram alert is sent under its own kind, cache-health" "cache-health" "$(cat "$W/tg.kind" 2>/dev/null)"
has "newest live chief inbox got the alert line" "[cache-health] cache-health ALERT" "$BR/consoles/live-chief.md"
[ ! -e "$BR/consoles/old-chief.md" ] && pass "inbox is never created for another chief" || fail "created a stray inbox"
check "inbox got one line" 1 "$(( $(wc -l < "$BR/consoles/live-chief.md") ))"
rm -f "$W/tg"
CACHE_HEALTH_ROOT="$W/no-such-root" bash "$P/scripts/eval/cache-health-cadence.sh" run --repo "$P" --dry-run >"$W/cadd.out" 2>&1
check "dry run with a failing check still exits non-zero" 2 $?
[ ! -e "$W/alerts.log" ] && pass "dry run raises no failure alert" || fail "dry run wrote an alert"
CACHE_HEALTH_ROOT="$W/no-such-root" bash "$P/scripts/eval/cache-health-cadence.sh" run --repo "$P" >"$W/cadf.out" 2>&1
check "real run with a failing check exits 1" 1 $?
has "real run raises the shared failure alert" "cache-health" "$W/alerts.log"
has "the failure alert names the hourly job's log file" "/cache-health-cadence.log" "$W/alerts.log"
rm -f "$W/alerts.log"
bash "$P/scripts/eval/cache-health-cadence.sh" run --repo "$P" >"$W/cad2.out" 2>&1
[ ! -e "$W/tg" ] && pass "second cadence run is silent" || fail "cadence repeated the alert"
if [ "$(uname -s)" = Linux ]; then
    mkdir -p "$W/stub-bin"
    printf '#!/bin/sh\necho "$*" >> "%s"\n' "$W/bun.log" > "$W/stub-bin/bun"
    chmod +x "$W/stub-bin/bun"
    printf '{"allowFrom":["4242"]}\n' > "$W/access.json"
    env -u CACHE_HEALTH_TELEGRAM_CMD -u MERGE_BLOCK_ALERT_CMD -u HIMMEL_TEST_FIXTURE PATH="$W/stub-bin:$PATH" HIMMEL_REAL_STATE_ASSUME_STATION=1 \
        HIMMEL_REAL_STATE_EXTRA_TOOL_DIRS="$W/stub-bin" TELEGRAM_ACCESS_PATH="$W/access.json" CACHE_HEALTH_CHIEF=no-inbox-chief \
        bash "$CAD" notify "from a test" >"$W/refused.out" 2>&1
    check "a refused Telegram send with no inbox is not delivered" 1 $?
    has "it says refused" "refused by the test guard" "$W/refused.out"
    hasnt "it does not say the send failed" "Telegram send failed" "$W/refused.out"
    [ ! -e "$W/bun.log" ] && pass "a refused send never runs bun" || fail "a refused send ran bun"
fi

cat > "$W/crontab" <<'SH'
#!/bin/sh
f="$STUB_DIR/crontab.txt"
if [ "$1" = "-l" ]; then [ -f "$f" ] && cat "$f" || { echo "no crontab for x" >&2; exit 1; }; else cat > "$f"; fi
SH
chmod +x "$W/crontab"
export CACHE_HEALTH_CRONTAB="$W/crontab" CACHE_HEALTH_RUNNER_DIR="$W/runner"
bash "$CAD" arm --dry-run >"$W/arm0.out" 2>&1
has "arm --dry-run shows the hourly entry" "7 * * * *" "$W/arm0.out"
[ ! -e "$W/crontab.txt" ] && pass "dry-run installs nothing" || fail "dry-run wrote a crontab"
bash "$CAD" arm --every-hours 5 --dry-run >"$W/arm5.out" 2>&1
check "arm refuses an interval that does not divide 24" 1 $?
bash "$CAD" arm >"$W/arm1.out" 2>&1
check "arm exits 0" 0 $?
has "crontab carries the task tag" "# HIMMEL-CacheHealth" "$W/crontab.txt"
bash "$CAD" arm >"$W/arm2.out" 2>&1
check "re-arm without --force refuses" 3 $?
bash "$CAD" status >"$W/st.out" 2>&1
has "status says ARMED" "ARMED" "$W/st.out"
cp "$W/crontab.txt" "$W/crontab.live"
printf '  # %s\n' "$(grep -F '# HIMMEL-CacheHealth' "$W/crontab.live" | head -1)" >"$W/crontab.txt"
bash "$CAD" status >"$W/st-paused.out" 2>&1
has "commented-out row says not armed" "not armed" "$W/st-paused.out"
cp "$W/crontab.live" "$W/crontab.txt"
has "runner is a generated script" "cache-health-cadence.sh" "$W/runner/cache-health-cadence.sh"
bash "$CAD" disarm >"$W/dis.out" 2>&1
hasnt "disarm removes the entry" "HIMMEL-CacheHealth" "$W/crontab.txt"

SP="$W/sum-proj"; SS="$W/sum-state"; mkdir -p "$SP"
cat > "$W/spy-probe.sh" <<SH
#!/usr/bin/env bash
printf '%s\n' "\$@" > "$W/probe.args"
exec bash "$DIR/cache-probe.sh" "\$@"
SH
chmod +x "$W/spy-probe.sh"
python3 -I "$W/gen.py" "$SP" "$NOW" 980000 20000
python3 -I "$PY" check --root "$SP" --state-dir "$SS" --now "$NOW" --notify-cmd "$SEND" --probe-script "$W/spy-probe.sh" >"$W/sum1.out" 2>&1
check "summary run exits 0" 0 $?
[ -f "$SS/summary.json" ] && pass "summary.json written by check" || fail "no summary.json"
NOW2=$((NOW + 3600))
python3 -I -c '
import datetime, json, os, sys
p, t = sys.argv[1], int(sys.argv[2])
iso = datetime.datetime.fromtimestamp(t, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z")
row = {"type": "assistant", "uuid": "unew", "timestamp": iso, "message": {
    "model": "claude-haiku-5-5", "id": "msg_new_%d" % t, "role": "assistant",
    "usage": {"input_tokens": 2, "cache_creation_input_tokens": 20000, "cache_read_input_tokens": 980000,
              "output_tokens": 5, "cache_creation": {"ephemeral_1h_input_tokens": 20000, "ephemeral_5m_input_tokens": 0}}}}
with open(p, "a") as f:
    f.write(json.dumps(row, separators=(",", ":")) + "\n")
os.utime(p, (t, t))
' "$SP/l1.jsonl" "$((NOW + 600))"
T_BEFORE="$(date +%s)"
python3 -I "$PY" check --root "$SP" --state-dir "$SS" --now "$NOW2" --notify-cmd "$SEND" --probe-script "$W/spy-probe.sh" >"$W/sum2.out" 2>&1
check "incremental summary run exits 0" 0 $?
T_AFTER="$(date +%s)"
has "incremental probe received changed file" "$SP/l1.jsonl" "$W/probe.args"
hasnt "incremental probe skipped unchanged file" "$SP/c1.jsonl" "$W/probe.args"
python3 -I -c '
import json, sys
s = json.load(open(sys.argv[1]))
since, until, lo, hi = int(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4]), int(sys.argv[5])
w = s.get("written_at")
ok = (s["schema"] == 1 and s["generated_at"] == until and isinstance(w, int) and lo <= w <= hi and w != until
      and s["window"] == {"since": since, "until": until}
      and s["fleet"]["sessions"] == 1 and [r["session"] for r in s["sessions"]] == ["l1"])
sys.exit(0 if ok else 1)' "$SS/summary.json" "$NOW" "$NOW2" "$T_BEFORE" "$T_AFTER" && pass "summary.json holds only the changed session for the last-run window" || fail "summary.json content wrong"
cp "$SS/summary.json" "$W/summary.prev"
cat > "$W/fail-probe.sh" <<SH
#!/usr/bin/env bash
printf 'ran\n' > "$W/fail-probe.ran"
exit 1
SH
cat > "$W/badutf8-probe.sh" <<SH
#!/usr/bin/env bash
printf 'ran\n' > "$W/badutf8-probe.ran"
printf '\377\376'
exit 0
SH
chmod +x "$W/fail-probe.sh" "$W/badutf8-probe.sh"
NOW3=$((NOW + 7200))
python3 -I "$W/gen.py" "$SP" "$NOW3" 980000 20000
printf 'null\n' > "$SS/metrics.json"
python3 -I "$PY" check --root "$SP" --state-dir "$SS" --now "$NOW3" --notify-cmd "$SEND" --probe-script "$W/fail-probe.sh" >"$W/sum3.out" 2>&1
check "failing summary probe leaves check exit code 0" 0 $?
[ -f "$W/fail-probe.ran" ] && pass "failing probe actually ran" || fail "failing probe did not run"
python3 -I -c 'import json,sys; sys.exit(0 if json.load(open(sys.argv[1]))["generated_at"] == int(sys.argv[2]) else 1)' "$SS/metrics.json" "$NOW3" && pass "failing probe still updates metrics.json" || fail "metrics.json not updated on probe failure"
cmp -s "$W/summary.prev" "$SS/summary.json" && pass "failing probe keeps the previous summary.json" || fail "failing probe overwrote summary.json"
NOW4=$((NOW + 10800))
python3 -I "$W/gen.py" "$SP" "$NOW4" 980000 20000
python3 -I "$PY" check --root "$SP" --state-dir "$SS" --now "$NOW4" --notify-cmd "$SEND" --probe-script "$W/badutf8-probe.sh" >"$W/sum4.out" 2>&1
check "non-UTF-8 probe output with exit 0 leaves check exit code 0" 0 $?
[ -f "$W/badutf8-probe.ran" ] && pass "non-UTF-8 probe actually ran" || fail "non-UTF-8 probe did not run"
cmp -s "$W/summary.prev" "$SS/summary.json" && pass "non-UTF-8 probe keeps the previous summary.json" || fail "non-UTF-8 probe overwrote summary.json"

echo "---"; echo "passed=$PASSED failed=$FAILED"
[ "$FAILED" -eq 0 ]
