#!/usr/bin/env bash
# evidence: transcript-archive.sh copies a Codex store (a .jsonl.zst unchanged after zstd -t, a top-level file, one ledger entry for a session renamed to .zst, a corrupt .zst refused and named) and an Antigravity conversation store (a live database with a write-ahead file through a backup that opens with every row), and leaves both sources unchanged.
# verify: feature
# mutate: scripts/history/transcript-archive.sh::case "$rel" in *.zst) isz=1 ;; esac
# not-shown: a real Codex or Antigravity store and their file names, the guide page, and macOS (https://www.sqlite.org/wal.html)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
# shellcheck source=../../../lib/portable-time.sh
. "scripts/lib/portable-time.sh" || exit 1
tool=scripts/history/transcript-archive.sh
[ -f "$tool" ] || fail "no transcript copy script at this ref"
for t in zstd sqlite3 python3; do command -v "$t" >/dev/null 2>&1 || fail "$t is missing"; done

w="$(mktemp -d "${TMPDIR:?}/ev-12906.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
holder=""
trap '[ -z "$holder" ] || kill "$holder" 2>/dev/null; rm -rf "$w"' EXIT
export HIMMEL_TMP_ROOT="$w/scratch"
mkdir -p "$HIMMEL_TMP_ROOT" "$w/codex" "$w/agy"

for rel in rollout-top rollout-zst rollout-renamed rollout-corrupt; do
    awk -v f="$rel" 'BEGIN { for (i = 0; i < 200; i++) printf "{\"n\":%d,\"file\":\"%s\"}\n", i, f }' > "$w/codex/$rel.jsonl"
done
zstd -q --rm "$w/codex/rollout-zst.jsonl" -o "$w/codex/rollout-zst.jsonl.zst"
printf 'not a zstd stream' > "$w/codex/rollout-corrupt.jsonl.zst"
rm "$w/codex/rollout-corrupt.jsonl"
portable_touch_ago 86400 "$w"/codex/rollout-*
sq() { sqlite3 -init /dev/null "$@"; }
src_sum() { (cd "$1" && find . -type f ! -name '*-shm' -exec sha256sum {} + | sort | sha256sum); }
codex_before="$(src_sum "$w/codex")"

echo "1. codex: the first run"
out="$(bash "$tool" --kind codex --source "$w/codex" --dest "$w/codex-out" 2>&1)"; rc=$?
printf '%s\n' "$out" | tail -4
[ "$rc" -eq 1 ] || fail "the codex run did not exit 1 for the corrupt file (rc=$rc)"
printf '%s\n' "$out" | grep -q 'REFUSED rollout-corrupt.jsonl.zst' || fail "the corrupt .zst was not refused by name"
[ ! -e "$w/codex-out/rollout-corrupt.jsonl.zst" ] || fail "the corrupt .zst was copied"
cmp -s "$w/codex/rollout-zst.jsonl.zst" "$w/codex-out/rollout-zst.jsonl.zst" || fail "the .jsonl.zst was not copied unchanged"
zstd -t -q "$w/codex-out/rollout-zst.jsonl.zst" || fail "the compressed copy fails zstd -t"
[ -f "$w/codex-out/rollout-top.jsonl.zst" ] || fail "the top-level file was not copied"
zstd -t -q "$w/codex-out/rollout-top.jsonl.zst" || fail "the top-level copy fails zstd -t"
[ "$(src_sum "$w/codex")" = "$codex_before" ] || fail "the codex source changed"

echo "2. codex: a session renamed to .jsonl.zst after the first run"
touch -r "$w/codex/rollout-top.jsonl" "$w/ref-top" || fail "the time of the session could not be kept"
zstd -q --rm "$w/codex/rollout-top.jsonl" -o "$w/codex/rollout-top.jsonl.zst" || fail "the session could not be renamed"
[ ! -e "$w/codex/rollout-top.jsonl" ] || fail "the session kept its old name"
touch -r "$w/ref-top" "$w/codex/rollout-top.jsonl.zst" || fail "the time of the session could not be set back"
rows="$(wc -l < "$w/codex-out/ledger.tsv")"
rm "$w/codex/rollout-corrupt.jsonl.zst"
out="$(bash "$tool" --kind codex --source "$w/codex" --dest "$w/codex-out" 2>&1)"; rc=$?
[ "$rc" -eq 0 ] || fail "the second codex run exited $rc"
[ "$(wc -l < "$w/codex-out/ledger.tsv")" -eq "$rows" ] || fail "the renamed session was copied a second time"

echo "3. antigravity: a live database with a write-ahead file"
cat > "$w/hold.py" <<'PY'
import os, sqlite3, sys, time
path, ready, stop = sys.argv[1:4]
c = sqlite3.connect(path)
c.execute("PRAGMA journal_mode=WAL")
c.execute("CREATE TABLE t (id INTEGER PRIMARY KEY, v TEXT)")
c.executemany("INSERT INTO t (v) VALUES (?)", [("base %d" % i,) for i in range(10)])
c.commit()
c.execute("PRAGMA wal_checkpoint(TRUNCATE)")
c.execute("PRAGMA wal_autocheckpoint=0")
c.executemany("INSERT INTO t (v) VALUES (?)", [("live %d" % i,) for i in range(100)])
c.commit()
open(ready, "w").close()
deadline = time.time() + 60
while not os.path.exists(stop) and time.time() < deadline:
    time.sleep(0.1)
c.close()
PY
python3 -I "$w/hold.py" "$w/agy/conv.db" "$w/ready" "$w/stop" &
holder=$!
for _ in $(seq 1 100); do [ -e "$w/ready" ] && break; sleep 0.1; done
portable_touch_ago 86400 "$w"/agy/conv.db*
agy_before="$(src_sum "$w/agy")"
mkdir "$w/plain"
cp "$w/agy/conv.db" "$w/plain/c.db"
[ "$(sq "$w/plain/c.db" 'SELECT count(*) FROM t' 2>/dev/null)" = 10 ] || { touch "$w/stop"; fail "a plain cp of the database does not hold its 10 older rows alone, so the fixture is not live"; }
out="$(bash "$tool" --kind antigravity --source "$w/agy" --dest "$w/agy-out" 2>&1)"; rc=$?
printf '%s\n' "$out" | tail -3
agy_after="$(src_sum "$w/agy")"
touch "$w/stop"
wait "$holder"
[ "$rc" -eq 0 ] || fail "the antigravity run exited $rc"
zstd -t -q "$w/agy-out/conv.db.zst" || fail "no valid compressed database copy"
zstd -dc "$w/agy-out/conv.db.zst" > "$w/open.db"
echo "   rows in the copy: $(sq "$w/open.db" 'SELECT count(*) FROM t')"
[ "$(sq "$w/open.db" 'SELECT count(*) FROM t')" = 110 ] || fail "the database copy does not hold all 110 rows"
[ "$(sq "$w/open.db" 'PRAGMA integrity_check')" = ok ] || fail "the database copy does not open cleanly"

echo "4. the database source is unchanged"
[ "$agy_after" = "$agy_before" ] || fail "the antigravity source changed"
echo "EVIDENCE-CLAIM holds"
