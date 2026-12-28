#!/usr/bin/env bash
# evidence: the state DB name check no longer lists evidence drivers that set HIMMEL_STATE_DB_DIR for sandbox isolation, still lists a reader outside them, and normal lint still refuses a state DB write in an evidence driver.
# not-shown: the full suite scripts/lint/test-check-state-db-writes.sh and the CI shard that runs it; this driver runs the lint itself on the checkout tree and on a small fixture tree
set -u

lint="$PWD/scripts/lint/check-state-db-writes.sh"
[ -f "$lint" ] || { echo "setup: $lint is absent"; exit 2; }
command -v python3 >/dev/null 2>&1 || { echo "setup: python3 is absent"; exit 2; }

w="$(mktemp -d "${TMPDIR:?}/ev-12728.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

bad=""
has() { case "$1" in *"$2"*) return 0 ;; *) return 1 ;; esac; }

echo "== 1. --names on this checkout (the names test-check-state-db-writes.sh LG5 pins)"
real="$(bash "$lint" --root "$PWD" --names 2>&1)"
real_rc=$?
printf '%s\n' "$real" | sed 's/^/   /'
want="$(sed -n 's/^EXPECTED=.* \(scripts\/himmel-doctor\.sh .*\))"$/\1/p' scripts/lint/test-check-state-db-writes.sh | tr ' ' '\n')"
echo "   exit code is 0: $([ "$real_rc" -eq 0 ] && echo yes || echo no)"
echo "   lists no evidence driver: $(has "$real" scripts/evidence/drivers/ && echo no || echo yes)"
echo "   lists exactly the files LG5 pins: $([ "$real" = "$want" ] && echo yes || echo no)"
[ "$real_rc" -eq 0 ] || bad="$bad names-exit-$real_rc"
case "$real" in *scripts/evidence/drivers/*) bad="$bad evidence-driver-listed" ;; esac
[ -n "$want" ] && [ "$real" = "$want" ] || bad="$bad names-differ-from-LG5"

echo
echo "== 2. fixture tree: a sandboxed driver and an outside reader"
fx="$w/fx"
mkdir -p "$fx/scripts/evidence/drivers/himmel" "$fx/scripts/other" "$fx/scripts/state" "$fx/marketplace"
printf '%s\n' "HIMMEL_STATE_DB_DIR=\"\$w/db\"" >"$fx/scripts/evidence/drivers/himmel/1.sh"
printf '%s\n' "sqlite3 -readonly \"\$w/db/himmel-state.db\" 'select 1'" >"$fx/scripts/other/reader.sh"
fx_names="$(bash "$lint" --root "$fx" --names 2>&1)"
fx_rc=$?
printf '%s\n' "$fx_names" | sed 's/^/   /'
echo "   exit code is 0: $([ "$fx_rc" -eq 0 ] && echo yes || echo no)"
echo "   lists the outside reader: $([ "$fx_names" = scripts/other/reader.sh ] && echo yes || echo no)"
[ "$fx_rc" -eq 0 ] || bad="$bad fixture-names-exit-$fx_rc"
[ "$fx_names" = scripts/other/reader.sh ] || bad="$bad fixture-names-wrong"

echo
echo "== 3. fixture tree: an evidence driver that writes the state DB, normal lint"
wr="$w/wr"
mkdir -p "$wr/scripts/evidence/drivers/himmel" "$wr/scripts/state" "$wr/marketplace"
cli=sqlite3 dbname=himmel-state
printf '%s\n' "$cli \"\$w/db/$dbname.db\" 'delete from t'" >"$wr/scripts/evidence/drivers/himmel/2.sh"
wr_out="$(bash "$lint" --root "$wr" 2>&1)"
wr_rc=$?
printf '%s\n' "$wr_out" | sed 's/^/   /'
echo "   exit code is 1: $([ "$wr_rc" -eq 1 ] && echo yes || echo no)"
echo "   names the driver: $(has "$wr_out" "STATE-DB-WRITE scripts/evidence/drivers/himmel/2.sh:1 sqlite3" && echo yes || echo no)"
[ "$wr_rc" -eq 1 ] || bad="$bad write-not-refused"
case "$wr_out" in *"STATE-DB-WRITE scripts/evidence/drivers/himmel/2.sh:1 sqlite3"*) ;; *) bad="$bad write-not-named" ;; esac

echo
if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
