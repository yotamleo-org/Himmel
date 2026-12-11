#!/usr/bin/env bash
# Promise: per-index qmd binary routing keeps an unmigrated v2 store on the bridge binary, never lets the v3 binary touch it, and fails closed on a bad map or an active maintenance marker.
# Platform guard (posix-bash): POSIX bash 3.2+.
# test-qmd-bin-per-index.sh - acceptance harness (B2 plan I1, R2-01) for scripts/lib/qmd-bin.sh routing through qmd-reindex.sh.
set -uo pipefail
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
BIN_LIB="$REPO/scripts/lib/qmd-bin.sh"
REINDEX="$REPO/scripts/luna/qmd-reindex.sh"
PASS=0; FAIL=0
W="$(mktemp -d -t qmd-bin-per-index.XXXXXX)" || exit 1
W="$(cd "$W" && pwd -P)"
trap 'rm -rf "$W"' EXIT

pass() { echo "  PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "  FAIL: $1"; [ $# -lt 2 ] || printf '    %s\n' "$2"; FAIL=$((FAIL+1)); }
assert_rc() { if [ "$3" = "$2" ]; then pass "$1"; else fail "$1" "expected rc=$2, got rc=$3"; fi; }
assert_eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1" "expected '$2', got '$3'"; fi; }
assert_contains() { if grep -qF -- "$2" <<<"$3"; then pass "$1"; else fail "$1" "missing: $2"; fi; }
assert_not_contains() { if grep -qF -- "$2" <<<"$3"; then fail "$1" "unexpected: $2"; else pass "$1"; fi; }

export HOME="$W/home" XDG_CACHE_HOME="$W/cache" XDG_CONFIG_HOME="$W/config"
unset QMD_REFRESH_STAMP QMD_REINDEX_STATE INDEX_PATH QMD_CONFIG_DIR QMD_MAINTENANCE_MARKER QMD_INDEX_BINARIES_FILE QMD_EMBED_MODEL QMD_RERANK_MODEL QMD_GENERATE_MODEL QMD_OPENAI_BASE_URL
export BUN_INSTALL="$W/bun-none"
CACHE="$XDG_CACHE_HOME/qmd"; CFG="$XDG_CONFIG_HOME/qmd"; MAP="$CFG/index-binaries.json"
mkdir -p "$HOME" "$CACHE" "$CFG" "$W/bin"
cd "$W" || exit 1
CALLS="$W/calls"

mock_bin() {
    local name="$1" max="$2"
    cat >"$W/bin/$name" <<MOCK
#!/bin/sh
echo "$name \$*" >> "$CALLS"
idx=index; prev=""
for a in "\$@"; do [ "\$prev" != --index ] || idx="\$a"; prev="\$a"; done
db="\${INDEX_PATH:-$CACHE/\$idx.sqlite}"
v=\$(python3 -I -c 'import sqlite3,sys; print(sqlite3.connect("file:"+sys.argv[1]+"?mode=ro", uri=True).execute("PRAGMA user_version").fetchone()[0])' "\$db" 2>/dev/null || echo 0)
if [ "\$v" -gt $max ]; then echo "$name: refusing user_version \$v" >&2; exit 1; fi
if [ "\$v" -ge 1 ] && [ "$name" = C ] && [ "\$v" -lt 3 ] && [ "\${QMD_MAINTENANCE_MIGRATE_V3:-}" != 1 ]; then echo "C: refusing unmigrated v\$v store outside maintenance" >&2; exit 1; fi
case "\$*" in *embed*) echo "All content hashes already have embeddings." ;; esac
exit 0
MOCK
    chmod +x "$W/bin/$name"
}
mock_bin B 2
mock_bin C 3

mkdb() { python3 -I -c 'import sqlite3,sys; c=sqlite3.connect(sys.argv[1]); c.execute("CREATE TABLE t(a)"); c.execute("PRAGMA user_version=%s" % sys.argv[2]); c.commit()' "$1" "$2"; }
sha() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1; else shasum -a 256 "$1" | cut -d' ' -f1; fi; }
calls() { cat "$CALLS" 2>/dev/null || true; }
reset_calls() { : >"$CALLS"; }
write_map() { printf '%s' "$1" >"$MAP"; }

mkdb "$CACHE/salus.sqlite" 2
mkdb "$CACHE/gmail.sqlite" 3
mkdb "$CACHE/index.sqlite" 3
for n in salus gmail index; do printf 'collections:\n  %s:\n    path: %s/notes\nmodels:\n  embed: hf:Qwen/Qwen3-Embedding-0.6B-GGUF/q8.gguf\n' "$n" "$W" >"$CFG/$n.yml"; done
SALUS_SHA=$(sha "$CACHE/salus.sqlite")
GOOD_MAP="{\"salus\":\"$W/bin/B\",\"gmail\":\"$W/bin/C\",\"default\":\"$W/bin/C\"}"

echo "TEST: --index salus (v2) routes to B; gmail and the default (v3) route to C"
write_map "$GOOD_MAP"; reset_calls
rc=0; bash "$BIN_LIB" --index salus update >/dev/null 2>&1 || rc=$?
assert_rc "salus rc 0" 0 "$rc"
assert_eq "salus hit only B" "B --index salus update" "$(calls)"
reset_calls
rc=0; bash "$BIN_LIB" --index gmail update >/dev/null 2>&1 || rc=$?
assert_rc "gmail rc 0" 0 "$rc"
assert_eq "gmail hit only C" "C --index gmail update" "$(calls)"
reset_calls
rc=0; bash "$BIN_LIB" update >/dev/null 2>&1 || rc=$?
assert_rc "default rc 0" 0 "$rc"
assert_eq "default hit only C" "C update" "$(calls)"
assert_eq "salus v2 store untouched" "$SALUS_SHA" "$(sha "$CACHE/salus.sqlite")"

echo "TEST: C refuses an unmigrated v2 store outside maintenance and leaves its digest unchanged"
write_map "{\"salus\":\"$W/bin/C\"}"; reset_calls
rc=0; out=$(bash "$BIN_LIB" --index salus update 2>&1) || rc=$?
if [ "$rc" -ne 0 ]; then pass "C on v2 refused (rc $rc)"; else fail "C on v2 refused" "rc 0"; fi
assert_contains "refusal names the unmigrated store" "outside maintenance" "$out"
assert_eq "salus digest unchanged after the refused open" "$SALUS_SHA" "$(sha "$CACHE/salus.sqlite")"

echo "TEST: B refuses a v3 store before mutating it"
write_map "{\"gmail\":\"$W/bin/B\"}"; reset_calls
GM_SHA=$(sha "$CACHE/gmail.sqlite")
rc=0; bash "$BIN_LIB" --index gmail update >/dev/null 2>&1 || rc=$?
if [ "$rc" -ne 0 ]; then pass "B on v3 refused (rc $rc)"; else fail "B on v3 refused" "rc 0"; fi
assert_eq "gmail digest unchanged after the refused open" "$GM_SHA" "$(sha "$CACHE/gmail.sqlite")"

echo "TEST: an invalid map entry fails closed rc 2 and starts no binary"
printf 'plain text' >"$W/notexec"
bad_entry() {
    local label="$1" body="$2"
    write_map "$body"; reset_calls
    rc=0; bash "$BIN_LIB" --index salus update >/dev/null 2>&1 || rc=$?
    assert_rc "$label rc 2" 2 "$rc"
    assert_eq "$label starts nothing" "" "$(calls)"
}
bad_entry "relative path" '{"salus":"bin/B"}'
bad_entry "missing file" "{\"salus\":\"$W/bin/none\"}"
bad_entry "non-executable file" "{\"salus\":\"$W/notexec\"}"
bad_entry "non-string entry" '{"salus":["/x"]}'
bad_entry "non-object map" '["salus"]'
bad_entry "malformed JSON" '{"salus":'

echo "TEST: a path-form --index with no mapping refuses rc 2; a mapped path routes"
printf 'collections:\n  zz:\n    path: %s/notes\n' "$W" >"$CFG/zz.yml"
mkdb "$CACHE/zz.sqlite" 2
write_map "$GOOD_MAP"; reset_calls
rc=0; out=$(bash "$BIN_LIB" --index "$CACHE/zz.sqlite" update 2>&1) || rc=$?
assert_rc "unmapped path form rc 2" 2 "$rc"
assert_contains "names the missing mapping" "explicit binary mapping" "$out"
assert_eq "unmapped path form starts nothing" "" "$(calls)"
write_map "{\"$CACHE/zz.sqlite\":\"$W/bin/B\"}"; reset_calls
rc=0; bash "$BIN_LIB" --index "$CACHE/zz.sqlite" update >/dev/null 2>&1 || rc=$?
assert_rc "mapped path form rc 0" 0 "$rc"
assert_contains "mapped path form hit B" "B " "$(calls)"

echo "TEST: an active maintenance marker refuses rc 10 before any binary runs"
write_map "$GOOD_MAP"
for m in "$CACHE/.maintenance.lock.marker" "$CACHE/.maintenance.marker"; do
    : >"$m"; reset_calls
    rc=0; out=$(bash "$BIN_LIB" --index salus update 2>&1) || rc=$?
    assert_rc "$(basename "$m") rc 10" 10 "$rc"
    assert_contains "$(basename "$m") named" "maintenance active" "$out"
    assert_eq "$(basename "$m") starts nothing" "" "$(calls)"
    rm -f "$m"
done

echo "TEST: the pinned invocation is the routing wrapper when the map exists, so the cadence never bakes one binary"
write_map "$GOOD_MAP"
pinned=$(bash -c '. "$1"; qmd_pinned_invocation' _ "$BIN_LIB" 2>&1)
assert_eq "pinned line 2 is qmd-bin.sh" "$BIN_LIB" "$(sed -n 2p <<<"$pinned")"
case "$(sed -n 1p <<<"$pinned")" in */bash) pass "pinned line 1 is bash" ;; *) fail "pinned line 1 is bash" "$pinned" ;; esac

echo "TEST: qmd-reindex.sh with no --qmd-bin routes each index through the map"
write_map "$GOOD_MAP"; reset_calls
rc=0; bash "$REINDEX" --index salus >/dev/null 2>&1 || rc=$?
assert_rc "reindex salus rc 0" 0 "$rc"
assert_contains "salus calls reached B" "B --index salus update" "$(calls)"
assert_not_contains "salus never reached C" "C " "$(calls)"
assert_eq "salus digest unchanged by reindex" "$SALUS_SHA" "$(sha "$CACHE/salus.sqlite")"
assert_eq "salus stamp written" yes "$([ -f "$CACHE/salus.refresh-stamp" ] && echo yes || echo no)"
reset_calls
rc=0; bash "$REINDEX" --index gmail >/dev/null 2>&1 || rc=$?
assert_rc "reindex gmail rc 0" 0 "$rc"
assert_contains "gmail calls reached C" "C --index gmail update" "$(calls)"
assert_not_contains "gmail never reached B" "B " "$(calls)"

echo "TEST: a maintenance marker stops the routed reindex before any binary and keeps the stamp"
printf 'keep\n' >"$CACHE/salus.refresh-stamp"; : >"$CACHE/.maintenance.lock.marker"; reset_calls
rc=0; bash "$REINDEX" --index salus >/dev/null 2>&1 || rc=$?
assert_rc "routed reindex under maintenance rc 10" 10 "$rc"
assert_eq "routed reindex under maintenance starts nothing" "" "$(calls)"
assert_eq "stamp kept" "keep" "$(cat "$CACHE/salus.refresh-stamp")"
rm -f "$CACHE/.maintenance.lock.marker"

echo
echo "test summary: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
