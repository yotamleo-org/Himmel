#!/usr/bin/env bash
# scripts/lanes/tests/test-worker-burn.sh — suite for scripts/lanes/worker-burn.sh against checked-in and temp transcript fixtures.
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
BURN="$HERE/../worker-burn.sh"
FIXTURE="$HERE/fixtures/leg-burn-sample.jsonl"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/worker-burn-test.XXXXXX")" || { echo "test-worker-burn: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$TMP"' EXIT

PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); echo "PASS $1"; }
fail() { FAIL=$((FAIL + 1)); echo "FAIL $1"; }
eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1: expected '$3', got '$2'"; fi; }
has() { case "$2" in *"$3"*) pass "$1";; *) fail "$1: '$3' not in '$2'";; esac; }

unset HIMMEL_WORKER_SESSION_PROFILE 2>/dev/null || true

out=$(bash "$BURN" "$FIXTURE"); rc=$?
eq "fixture exits 0" "$rc" "0"
eq "one line, every field, hand-computed" "$out" \
   "worker-burn leg-burn-sample.jsonl: calls=4 avg-ctx=963 first-turn=1.2k out=185 compactions=2 text-only=2 cache-read=3.6k cache-create=250 input=4 cache-health=99.9% cost-eq=1.6k floor-share=133.7% compaction-rewarm=650 price-model=unknown cr-weight=0.1 unknown-model-calls=4"

has "cache-read sum" "$out" "cache-read=3.6k"
has "cache-create sum" "$out" "cache-create=250"
has "input sum" "$out" "input=4"
has "cache-health pct" "$out" "cache-health=99.9%"
has "cost-eq weighted sum" "$out" "cost-eq=1.6k"
has "floor-share pct" "$out" "floor-share=133.7%"
has "compaction-rewarm" "$out" "compaction-rewarm=650"

out_override=$(WORKER_SESSION_BURN_W_CACHE_READ=1 bash "$BURN" "$FIXTURE")
has "cache-read weight override changes cost-eq" "$out_override" "cost-eq=4.8k"

out_raw=$(bash "$BURN" --raw "$FIXTURE")
eq "--raw: same line except the four counters are exact integers" "$out_raw" \
   "worker-burn leg-burn-sample.jsonl: calls=4 avg-ctx=963 first-turn=1.2k out=185 compactions=2 text-only=2 cache-read=3600 cache-create=250 input=4 cache-health=99.9% cost-eq=1601.5 floor-share=133.7% compaction-rewarm=650 price-model=unknown cr-weight=0.1 unknown-model-calls=4"
eq "default output matches --raw except the four k-rounded counters" "$out" \
   "worker-burn leg-burn-sample.jsonl: calls=4 avg-ctx=963 first-turn=1.2k out=185 compactions=2 text-only=2 cache-read=3.6k cache-create=250 input=4 cache-health=99.9% cost-eq=1.6k floor-share=133.7% compaction-rewarm=650 price-model=unknown cr-weight=0.1 unknown-model-calls=4"

out_raw_env=$(WORKER_SESSION_BURN_RAW=1 bash "$BURN" "$FIXTURE")
eq "WORKER_SESSION_BURN_RAW=1 env is equivalent to --raw" "$out_raw_env" "$out_raw"

profile_out=$(HIMMEL_WORKER_SESSION_PROFILE=worker-impl bash "$BURN" "$FIXTURE")
eq "env profile appends only the last field" "$profile_out" "$out profile=worker-impl"
profile_out=$(HIMMEL_WORKER_SESSION_PROFILE=worker-impl bash "$BURN" --profile design,design-motion "$FIXTURE")
eq "explicit profile overrides env and accepts a profile list" "$profile_out" "$out profile=design,design-motion"
profile_out=$(bash "$BURN" --raw --profile worker-impl "$FIXTURE")
eq "--raw before --profile preserves exact integers" "$profile_out" "$out_raw profile=worker-impl"
profile_out=$(bash "$BURN" --profile worker-impl --raw "$FIXTURE")
eq "--raw after --profile preserves exact integers" "$profile_out" "$out_raw profile=worker-impl"
profile_out=$(bash "$BURN" --profile A_1.b-2,c "$FIXTURE")
eq "all allowed profile characters survive unchanged" "$profile_out" "$out profile=A_1.b-2,c"
for bad_profile in 'bad profile' 'bad/profile' 'bad=profile' 'bad;profile' ''; do
    bash "$BURN" --profile "$bad_profile" "$FIXTURE" >/dev/null 2>&1; profile_rc=$?
    eq "invalid explicit profile '$bad_profile' exits 2" "$profile_rc" "2"
done
HIMMEL_WORKER_SESSION_PROFILE='bad profile' bash "$BURN" "$FIXTURE" >/dev/null 2>&1; profile_rc=$?
eq "invalid env profile exits 2" "$profile_rc" "2"
bash "$BURN" --profile >/dev/null 2>&1; profile_rc=$?
eq "missing profile value exits 2" "$profile_rc" "2"
profile_out=$(HIMMEL_WORKER_SESSION_PROFILE='' bash "$BURN" "$FIXTURE")
eq "empty env profile leaves output byte-identical" "$profile_out" "$out"

rows=$(grep -c '"type":"assistant"' "$FIXTURE")
eq "the fixture really does have more rows than calls" "$rows" "6"
has "calls counts message ids, not rows" "$out" "calls=4"

has "first-turn is the first call's context" "$out" "first-turn=1.2k"

mkdir -p "$TMP/projects/-some-repo"
cp "$FIXTURE" "$TMP/projects/-some-repo/fixture-0000.jsonl"
out2=$(WORKER_SESSION_BURN_PROJECTS_DIR="$TMP/projects" bash "$BURN" leg-burn-fixture-legN000); rc2=$?
eq "a bare session name resolves via the custom-title row" "$rc2" "0"
has "resolved transcript reports the same numbers" "$out2" "calls=4 avg-ctx=963"

out3=$(WORKER_SESSION_BURN_PROJECTS_DIR="$TMP/projects" bash "$BURN" no-such-worker 2>&1); rc3=$?
eq "an unknown session name exits 2" "$rc3" "2"
has "and says what it searched" "$out3" "no transcript found for session name"

out4=$(bash "$BURN" "$TMP/nope.jsonl" 2>&1); rc4=$?
eq "a missing transcript path exits 2" "$rc4" "2"
has "and names the path" "$out4" "no such transcript"

out5=$(bash "$BURN" 2>&1); rc5=$?
eq "no argument exits 2" "$rc5" "2"
has "and prints usage" "$out5" "usage: worker-burn.sh"

printf '%s\n' '{"type":"custom-title","customTitle":"empty-worker","sessionId":"x"}' \
              '{"type":"user","message":{"role":"user","content":"load the brief and continue"}}' \
              > "$TMP/empty.jsonl"
out6=$(bash "$BURN" "$TMP/empty.jsonl" 2>&1); rc6=$?
eq "a transcript with no assistant calls exits 3, not 0" "$rc6" "3"
has "and says the arm never ran" "$out6" "the arm never ran"

printf '%s\n' \
    '{"type":"custom-title","customTitle":"empty-fields-worker","sessionId":"e1"}' \
    '{"type":"assistant","message":{"id":"m1","content":[{"type":"text","text":"hi"}],"usage":{}}}' \
    > "$TMP/empty-fields.jsonl"
mkdir -p "$TMP/cutspy"
REAL_CUT="$(command -v cut)"
printf '#!/usr/bin/env bash\necho cut >> "%s/cut.hits"\nexec "%s" "$@"\n' "$TMP" "$REAL_CUT" > "$TMP/cutspy/cut"
chmod +x "$TMP/cutspy/cut"
rm -f "$TMP/cut.hits"
out_ef=$(PATH="$TMP/cutspy:$PATH" bash "$BURN" "$TMP/empty-fields.jsonl"); rc_ef=$?
eq "empty usage/model fields parse cleanly with rc 0" "$rc_ef" "0"
has "empty usage/model keeps calls=1 and unknown model" "$out_ef" "calls=1 avg-ctx=0 first-turn=0 out=0 compactions=0 text-only=1 cache-read=0 cache-create=0 input=0"
eq "summary split does not fork cut" "$(wc -l < "$TMP/cut.hits" 2>/dev/null | tr -d '[:space:]')" ""

mkdir -p "$TMP/mproj/a"
cp "$FIXTURE" "$TMP/mproj/a/older-name.jsonl"
printf '%s\n' \
    '{"type":"custom-title","customTitle":"leg-burn-fixture-legN000","sessionId":"s2"}' \
    '{"type":"assistant","message":{"id":"m9","model":"claude-sonnet-5-6","content":[{"type":"text","text":"ok"}],"usage":{"input_tokens":7,"cache_read_input_tokens":0,"cache_creation_input_tokens":0,"output_tokens":3}}}' \
    > "$TMP/mproj/a/zzz-newer-name.jsonl"
touch -t 202601010000 "$TMP/mproj/a/zzz-newer-name.jsonl"
touch -t 202606010000 "$TMP/mproj/a/older-name.jsonl"
out_mt=$(WORKER_SESSION_BURN_PROJECTS_DIR="$TMP/mproj" bash "$BURN" leg-burn-fixture-legN000); rc_mt=$?
eq "newest-mtime transcript wins even when older filename" "$rc_mt" "0"
has "older-name.jsonl (newer mtime) selected" "$out_mt" "older-name.jsonl: calls=4"

mkdir -p "$TMP/nopy"
for _t in bash jq awk grep sed date stat tr basename dirname cat; do
    _p="$(command -v "$_t" 2>/dev/null || true)"
    [ -n "$_p" ] && ln -sf "$_p" "$TMP/nopy/$_t"
done
out_nopy=$(PATH="$TMP/nopy" WORKER_SESSION_BURN_PROJECTS_DIR="$TMP/mproj" bash "$BURN" leg-burn-fixture-legN000); rc_nopy=$?
eq "non-python3 fallback resolves session name cleanly" "$rc_nopy" "0"
has "non-python3 fallback picks same newest-mtime file" "$out_nopy" "older-name.jsonl: calls=4"

mkdir -p "$TMP/badpy"
printf '#!/bin/sh\necho "%s"\necho hit >> "%s"\nexit 1\n' "$FIXTURE" "$TMP/badpy.hits" > "$TMP/badpy/python3"
chmod +x "$TMP/badpy/python3"
rm -f "$TMP/badpy.hits"
out_badpy=$(PATH="$TMP/badpy:$PATH" WORKER_SESSION_BURN_PROJECTS_DIR="$TMP/mproj" bash "$BURN" leg-burn-fixture-legN000 2>&1); rc_badpy=$?
eq "the failing python3 is the one that ran" "$(grep -c hit "$TMP/badpy.hits" 2>/dev/null)" "1"
PATH="$TMP/badpy:$PATH" WORKER_SESSION_BURN_PROJECTS_DIR="$TMP/mproj" bash "$BURN" no-such-session >/dev/null 2>&1
eq "a failing python3 leaves no path behind when nothing matches" "$?" "2"
eq "a python3 that fails still resolves the session name" "$rc_badpy" "0"
has "a failing python3 falls back to the same newest-mtime file" "$out_badpy" "older-name.jsonl: calls=4"

REAL_PY="$(command -v python3)"
if [ -n "$REAL_PY" ]; then
mkdir -p "$TMP/nommap"
cat > "$TMP/nommap/python3" <<'SH'
#!/usr/bin/env bash
exec "$REAL_PY" -I -c "import mmap
def refuse(*a, **k):
    open('$MARK', 'w').close()
    raise OSError
mmap.mmap = refuse
$3" "$4" "$5"
SH
chmod +x "$TMP/nommap/python3"
rm -f "$TMP/nommap.hit"
out_nommap=$(MARK="$TMP/nommap.hit" REAL_PY="$REAL_PY" PATH="$TMP/nommap:$PATH" WORKER_SESSION_BURN_PROJECTS_DIR="$TMP/mproj" bash "$BURN" leg-burn-fixture-legN000 2>&1)
eq "the refused map was reached" "$([ -e "$TMP/nommap.hit" ] && echo yes || echo no)" "yes"
has "a file system that refuses mmap still resolves the session name" "$out_nommap" "older-name.jsonl: calls=4"
else
    echo "SKIP: python3 not installed (mmap rows)"
fi

echo "---"
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
