#!/usr/bin/env bash
# Promise: a script outside scripts/state/ that opens the state database for writing is named and refused, its read-only twin passes, and the real tree is clean.
# Platform guard (posix-bash): POSIX bash 3.2+.

# shellcheck disable=SC2016
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
REPO="$(cd "$SELF_DIR/../.." && pwd)"
LINT="$SELF_DIR/check-state-db-writes.sh"

PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1"; }

if [ ! -f "$LINT" ]; then
    echo "FAIL: $LINT does not exist yet (RED)"
    exit 1
fi

# shellcheck source=scripts/lib/himmel-tmp.sh
. "$REPO/scripts/lib/himmel-tmp.sh" || { echo "cannot load himmel-tmp.sh" >&2; exit 1; }
T="$(himmel_tmp_mkdir state-db-writes)" || { echo "cannot make a scratch dir" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT
export TMPDIR="$T"

N=0
die() { echo "cannot set up the fixture: $1" >&2; exit 1; }
mkroot() { N=$((N + 1)); R="$T/r$N"; mkdir -p "$R/scripts/other" "$R/scripts/state" "$R/marketplace" || die "$R"; }
put() { { mkdir -p "$(dirname "$R/$1")" && printf '%s\n' "$2" > "$R/$1"; } || die "$R/$1"; }
lint() { OUT="$(bash "$LINT" --root "$R" "$@" 2>&1)"; RC=$?; }
has() { case "$OUT" in *"$1"*) return 0 ;; *) return 1 ;; esac; }
want() {
    if [ "$RC" -eq "$2" ]; then pass "$1"; else fail "$1 -> rc=$RC, wanted $2: $OUT"; fi
}
named() {
    if has "STATE-DB-WRITE $2"; then pass "$1"; else fail "$1 -> not named: $OUT"; fi
}

DB='"$HOME/.himmel/state/db/himmel-state.db"'

echo "== LG1: sqlite3 CLI =="
mkroot
put scripts/other/w.sh "sqlite3 $DB \"INSERT INTO events VALUES (1);\""
lint
want "LG1 write exits 1" 1
named "LG1 write is named" "scripts/other/w.sh:1 sqlite3"
mkroot
put scripts/other/r.sh "sqlite3 -readonly $DB \"SELECT 1;\""
lint
want "LG1 -readonly twin exits 0" 0
if has "state-db-writes: ok"; then pass "LG1 twin prints ok"; else fail "LG1 twin prints ok: $OUT"; fi

echo "== LG2: node:sqlite =="
mkroot
put scripts/other/w.mjs "const db = new DatabaseSync(join(process.env.HIMMEL_STATE_DB_DIR, 'himmel-state.db'));"
lint
want "LG2 write exits 1" 1
named "LG2 write is named" "scripts/other/w.mjs:1 DatabaseSync"
mkroot
put scripts/other/r.mjs "const db = new DatabaseSync(join(process.env.HIMMEL_STATE_DB_DIR, 'himmel-state.db'), { readOnly: true });"
lint
want "LG2 readOnly twin exits 0" 0

echo "== LG3: bun:sqlite =="
mkroot
put scripts/other/w.ts "const db = new Database(join(process.env.HIMMEL_STATE_DB_DIR!, 'himmel-state.db'));"
lint
want "LG3 write exits 1" 1
named "LG3 write is named" "scripts/other/w.ts:1 Database"
mkroot
put scripts/other/r.ts "const db = new Database(join(process.env.HIMMEL_STATE_DB_DIR!, 'himmel-state.db'), { readonly: true });"
lint
want "LG3 readonly twin exits 0" 0

echo "== LG4: python sqlite3 =="
mkroot
put scripts/other/w.py "db = sqlite3.connect(os.path.join(os.environ['HIMMEL_STATE_DB_DIR'], 'himmel-state.db'))"
lint
want "LG4 write exits 1" 1
named "LG4 write is named" "scripts/other/w.py:1 sqlite3.connect"
mkroot
put scripts/other/r.py "db = sqlite3.connect('file:' + os.path.join(os.environ['HIMMEL_STATE_DB_DIR'], 'himmel-state.db') + '?mode=ro', uri=True)"
lint
want "LG4 mode=ro twin exits 0" 0

echo "== LG4b: the usage database =="
mkroot
put scripts/other/t.sh 'sqlite3 "$HIMMEL_TELEMETRY_DB_DIR/himmel-telemetry.db" "DELETE FROM hook_runs;"'
put scripts/other/t.mjs "const db = new DatabaseSync('himmel-telemetry.db');"
lint
want "LG4b write exits 1" 1
named "LG4b sqlite3 write is named" "scripts/other/t.sh:1 sqlite3"
named "LG4b node write is named" "scripts/other/t.mjs:1 DatabaseSync"
for reader in scripts/lib/go-gate.sh scripts/lib/a-helper.sh scripts/state/t.sh marketplace/plugins/x/t.sh; do
    mkroot
    put "$reader" 'sqlite3 -readonly himmel-telemetry.db "SELECT 1;"'
    lint
    want "LG4b $reader that only reads it exits 1" 1
    if has "USAGE-DB-NAMED $reader:1"; then pass "LG4b $reader is named"; else fail "LG4b $reader is named: $OUT"; fi
done
mkroot
put scripts/lib/a-helper "$(printf '#!/bin/sh\nsqlite3 -readonly himmel-telemetry.db "SELECT 1;"')"
put scripts/lib/NOTES 'himmel-telemetry.db was the usage store'
lint
want "LG4b a helper without a file ending exits 1" 1
if has "USAGE-DB-NAMED scripts/lib/a-helper:2" && ! has "NOTES"; then pass "LG4b only the program is named, not the note"; else fail "LG4b a helper without a file ending: $OUT"; fi
mkroot
put scripts/other/test-t.sh 'sqlite3 -readonly himmel-telemetry.db "SELECT 1;"'
lint
want "LG4b a test that reads it exits 0" 0

echo "== LG5: the real tree =="
OUT="$(bash "$LINT" --root "$REPO" 2>&1)"; RC=$?
want "LG5 real tree exits 0" 0
OUT="$(bash "$LINT" --root "$REPO" --names 2>&1)"; RC=$?
EXPECTED="$(printf '%s\n' scripts/himmel-doctor.sh scripts/qa/build-sanitized-snapshot.mjs scripts/qa/qa-world.mjs scripts/qa/snapshot.test.mjs scripts/telegram/operator-digest.test.ts)"
if [ "$OUT" = "$EXPECTED" ] && [ "$RC" -eq 0 ]; then pass "LG5 --names lists only the known readers and the blackbox sandbox builder"; else fail "LG5 unexpected state DB references -> rc=$RC: $OUT"; fi

echo "== LG6: scope =="
W="sqlite3 $DB \"INSERT INTO events VALUES (1);\""
mkroot
put scripts/state/w.sh "$W"
put scripts/state/tests/fx.sh "$W"
lint
want "LG6 writer under scripts/state/ passes" 0
mkroot
put scripts/other/w.sh "$W"
lint
want "LG6 same file under scripts/other/ fails" 1
mkroot
put scripts/other/a.bash "$W"
put scripts/other/b.js "const db = new DatabaseSync('himmel-state.db');"
put scripts/other/c.mts "const db = new Database('himmel-state.db');"
put marketplace/d.py "db = sqlite3.connect('himmel-state.db')"
lint
want "LG6 .bash .js .mts and marketplace/ positives fail" 1
for f in a.bash b.js c.mts; do named "LG6 $f found" "scripts/other/$f:1"; done
named "LG6 marketplace .py found" "marketplace/d.py:1"
mkroot
put scripts/other/notes.md "$W"
lint
want "LG6 a .md is not scanned" 0
mkroot
put scripts/other/ok.sh "echo hi"
put marketplace/p/LICENSE "MIT License"
lint
want "LG6 a plain text file found last does not fail the scan" 0
mkroot
put scripts/other/w.sh "$W"
put scripts/other/ok.sh "echo hi"
lint "$R/scripts/other/ok.sh"
want "LG6 explicit clean file passes" 0
lint "$R/scripts/other/w.sh"
want "LG6 explicit bad file fails" 1
lint ./scripts/other/w.sh
want "LG6 explicit ./ spelling is still scanned" 1
mkroot
put "scripts/other/w space.sh" "$W"
lint
named "LG6 a name with a space is still scanned" "scripts/other/w space.sh:1 sqlite3"
mkroot
put scripts/other/n.sh "sqlite3 -readonly $DB 'select 1'"
put scripts/state/n.sh "$W"
lint --names
want "LG6 --names exits 0" 0
if has "scripts/other/n.sh"; then pass "LG6 --names lists the outside reader"; else fail "LG6 --names lists the outside reader: $OUT"; fi
if has "scripts/state/n.sh"; then fail "LG6 --names skips scripts/state/: $OUT"; else pass "LG6 --names skips scripts/state/"; fi
lint --bogus
want "LG6 unknown flag exits 2" 2
mkroot
put scripts/evidence/drivers/himmel/1.sh 'HIMMEL_STATE_DB_DIR="$w/db"'
put scripts/other/n.sh "sqlite3 -readonly $DB 'select 1'"
lint --names
want "LG6 --names with an evidence driver exits 0" 0
if has "scripts/other/n.sh"; then pass "LG6 --names still lists the outside reader beside a driver"; else fail "LG6 --names lists the outside reader beside a driver: $OUT"; fi
if has "scripts/evidence/drivers/"; then fail "LG6 --names skips evidence drivers: $OUT"; else pass "LG6 --names skips evidence drivers"; fi
mkroot
put scripts/evidence/drivers/himmel/2.sh "$W"
lint
want "LG6 a state DB write in an evidence driver still fails normal lint" 1
named "LG6 evidence driver write is named" "scripts/evidence/drivers/himmel/2.sh:1 sqlite3"

echo "== LG8: bun:sqlite writers the line check misses =="
BUN_IMPORT="import { Database } from 'bun:sqlite';"
mkroot
put scripts/other/bound.ts "$BUN_IMPORT
const path = join(process.env.HIMMEL_STATE_DB_DIR!, 'himmel-state.db');
const db = new Database(path);"
put scripts/other/open.ts "const db = Database.open(join(dir, 'himmel-state.db'));"
put scripts/other/alias.ts "import { Database as Bun } from 'bun:sqlite';
const db = new Bun(join(dir, 'himmel-state.db'));
const open = Bun.open(join(dir, 'himmel-state.db'));"
put scripts/other/multi.ts "const db = new Database(
  join(dir, 'himmel-state.db'),
  { create: true }
);"
lint
want "LG8 writers exit 1" 1
named "LG8 path bound on another line" "scripts/other/bound.ts:3 Database"
named "LG8 Database.open" "scripts/other/open.ts:1 Database"
named "LG8 alias and alias.open" "scripts/other/alias.ts:2 Database"
named "LG8 alias.open" "scripts/other/alias.ts:3 Database"
named "LG8 multi-line call" "scripts/other/multi.ts:1 Database"
mkroot
put scripts/other/r.ts "$BUN_IMPORT
const path = join(process.env.HIMMEL_STATE_DB_DIR!, 'himmel-state.db');
const db = new Database(path, { readonly: true });
const db2 = Database.open(path, { readonly: true });
const mem = new Database(':memory:');"
lint
want "LG8 read-only readers and an unrelated in-memory DB exit 0" 0
mkroot
put scripts/state/w.ts "const db = Database.open(join(dir, 'himmel-state.db'));"
put scripts/other/test-w.ts "const path = join(dir, 'himmel-state.db');
const db = new Database(path);"
lint
want "LG8 scripts/state/ and a test-* file are not scanned by the binding pass" 0

echo "== LG10: a file another program removes while the scan runs =="
mkroot
put scripts/other/gone.sh "sqlite3 -readonly $DB \"SELECT 1;\""
put scripts/other/stays.sh "sqlite3 -readonly $DB \"SELECT 1;\""
{ mkdir -p "$T/shim" && cp "$R/scripts/other/gone.sh" "$T/gone.keep"; } || die "$T/shim"
{ printf '#!/bin/sh\nrm -f "%s"\nexec "%s" "$@"\n' "$R/scripts/other/gone.sh" "$(command -v grep)" > "$T/shim/grep" && chmod +x "$T/shim/grep"; } || die "$T/shim/grep"
OUT="$(PATH="$T/shim:$PATH" bash "$LINT" --root "$R" --names 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && [ "$OUT" = scripts/other/stays.sh ]; then pass "LG10 --names passes over it and names the rest"; else fail "LG10 --names -> rc=$RC: $OUT"; fi
cp "$T/gone.keep" "$R/scripts/other/gone.sh" || die "$R/scripts/other/gone.sh"
OUT="$(PATH="$T/shim:$PATH" bash "$LINT" --root "$R" 2>&1)"; RC=$?
want "LG10 the scan for writers passes over it" 0
cp "$T/gone.keep" "$R/scripts/other/gone.sh" || die "$R/scripts/other/gone.sh"
{ printf '#!/bin/sh\nrm -f "%s"\n"%s" "$@"\nrc=$?\ncp "%s" "%s"\nexit "$rc"\n' "$R/scripts/other/gone.sh" "$(command -v grep)" "$T/gone.keep" "$R/scripts/other/gone.sh" > "$T/shim/grep"; } || die "$T/shim/grep"
OUT="$(PATH="$T/shim:$PATH" bash "$LINT" --root "$R" --names 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && [ "$OUT" = scripts/other/stays.sh ]; then pass "LG10 --names passes over a file that is back after the search"; else fail "LG10 file back after the search -> rc=$RC: $OUT"; fi
printf '#!/bin/sh\nexit 2\n' > "$T/shim/grep"
OUT="$(PATH="$T/shim:$PATH" bash "$LINT" --root "$R" --names 2>&1)"; RC=$?
if [ "$RC" -eq 2 ] && has "cannot search the targets"; then pass "LG10 a search that fails for another reason is refused"; else fail "LG10 failed search -> rc=$RC: $OUT"; fi

echo "== LG7: impacted selection =="
cd "$REPO" || exit 1
SEL="$REPO/scripts/cr/impacted-suites.sh"
printf 'scripts/lint/check-state-db-writes.sh\n' > "$T/p1"
OUT="$(bash "$SEL" --paths-file "$T/p1" HEAD..HEAD --shell 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && has "scripts/lint/test-check-state-db-writes.sh"; then pass "LG7 the lint selects this suite"; else fail "LG7 the lint selects this suite -> rc=$RC: $OUT"; fi
printf 'scripts/lint/flag-%s\n' 'parity.sh' > "$T/p2"
OUT="$(bash "$SEL" --paths-file "$T/p2" HEAD..HEAD --shell 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && ! has "test-check-state-db-writes.sh"; then pass "LG7 an unrelated existing path does not select it (CONTROL: the ceiling)"; else fail "LG7 unrelated path -> rc=$RC: $OUT"; fi

echo "== LG9: a changed reference selects it through the content rules =="
SUITE_PATH="scripts/lint/$(basename "$0")"
FX="$T/fx"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t
mkdir -p "$FX/scripts/lint" "$FX/scripts/other"
TICK_PATH=scripts/handover/chief-kit/test-tick-state-db.sh
mkdir -p "$FX/scripts/handover/chief-kit"
printf '#!/usr/bin/env bash\nexit 0\n' > "$FX/$SUITE_PATH"
for tick_part in "" -b -c; do printf '#!/usr/bin/env bash\nexit 0\n' > "$FX/${TICK_PATH%.sh}$tick_part.sh"; done
printf 'echo plain\n' > "$FX/scripts/lint/plain-lint.sh"
printf 'sqlite3 -readonly "$HIMMEL_STATE_DB_DIR/x" "SELECT 1"\n' > "$FX/scripts/other/dir-reader.sh"
printf 'sqlite3 -readonly himmel-state.db "SELECT 1"\n' > "$FX/scripts/other/file-reader.sh"
git init -q -b main "$FX" || { echo "cannot make the LG9 fixture" >&2; exit 1; }
git -C "$FX" add -A || { echo "cannot stage the LG9 fixture" >&2; exit 1; }
git -C "$FX" commit -q -m base || { echo "cannot commit the LG9 fixture" >&2; exit 1; }
FX_BASE="$(git -C "$FX" rev-parse HEAD)"
fx_select() {
    git -C "$FX" checkout -q -B "$1" "$FX_BASE" || return 1
    "$2" || return 1
    git -C "$FX" add -A && git -C "$FX" commit -q -m "$1" || return 1
    OUT="$(cd "$FX" && bash "$SEL" "$FX_BASE..HEAD" --shell 2>&1)"; RC=$?
}
fx_listed() { grep -qxF -- "$1" <<<"$OUT"; }
fx_add_dir() { printf 'x="$HIMMEL_STATE_DB_DIR"\n' > "$FX/scripts/other/new-dir.sh"; }
fx_add_file() { printf 'x=himmel-state.db\n' > "$FX/scripts/other/new-file.sh"; }
fx_rm_dir() { printf 'echo gone\n' > "$FX/scripts/other/dir-reader.sh"; }
fx_rm_file() { printf 'echo gone\n' > "$FX/scripts/other/file-reader.sh"; }
fx_other() { printf 'echo plain2\n' >> "$FX/scripts/lint/plain-lint.sh"; }
for c in "add_dir:a new HIMMEL_STATE_DB_DIR reference" "add_file:a new himmel-state.db reference" "rm_dir:a removed HIMMEL_STATE_DB_DIR reference" "rm_file:a removed himmel-state.db reference"; do
    if fx_select "lg9-${c%%:*}" "fx_${c%%:*}" && [ "$RC" -eq 0 ] && fx_listed "$SUITE_PATH"; then pass "LG9 ${c#*:} selects this suite"; else fail "LG9 ${c#*:} -> rc=$RC: $OUT"; fi
done
fx_tick() { printf 'unit=himmel-state-ledger\n' > "$FX/scripts/other/unit.sh"; }
if fx_select lg9-tick fx_tick && [ "$RC" -eq 0 ] && fx_listed "$TICK_PATH" && fx_listed "${TICK_PATH%.sh}-b.sh" && fx_listed "${TICK_PATH%.sh}-c.sh" && ! has "$SUITE_PATH"; then pass "LG9 a himmel-state literal selects the three parts of the tick suite and not this one"; else fail "LG9 tick literal -> rc=$RC: $OUT"; fi
if fx_select lg9-other fx_other && [ "$RC" -eq 0 ] && ! has "$SUITE_PATH" && ! has "$TICK_PATH"; then pass "LG9 an unrelated change does not select it in the fixture"; else fail "LG9 unrelated fixture change -> rc=$RC: $OUT"; fi

echo
echo "state-db-writes suite: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
