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

echo "== LG5: the real tree =="
OUT="$(bash "$LINT" --root "$REPO" 2>&1)"; RC=$?
want "LG5 real tree exits 0" 0
OUT="$(bash "$LINT" --root "$REPO" --names 2>&1)"; RC=$?
EXPECTED="$(printf '%s\n' scripts/himmel-doctor.sh scripts/qa/build-sanitized-snapshot.mjs scripts/qa/qa-world.mjs scripts/qa/snapshot.test.mjs scripts/telegram/operator-digest.test.ts scripts/telemetry/read.mjs scripts/telemetry/tests/telemetry.test.mjs)"
if [ "$OUT" = "$EXPECTED" ] && [ "$RC" -eq 0 ]; then pass "LG5 --names lists only telemetry overlap checks, the blackbox sandbox builder and the operator digest test";else fail "LG5 unexpected state DB references -> rc=$RC: $OUT"; fi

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

echo "== telemetry isolation =="
mkroot
put scripts/state/w.cjs 'const db = new DatabaseSync(
  process.env.HIMMEL_TELEMETRY_DB_DIR,
  { readOnly: false }
);'
put scripts/other/w.tsx 'const db = new Database("himmel-telemetry.db", { readOnly: true });'
put scripts/other/alias.mjs 'import { DatabaseSync as D } from "node:sqlite";
const file = join(process.env.HIMMEL_TELEMETRY_DB_DIR, "himmel-telemetry.db");
const db = new D(file, { readonly: true });
const reader = new D(file, { readOnly: true });'
put scripts/other/api.mjs 'import { openTelemetryWriter as writer } from "../telemetry/db.mjs";
const db = writer();'
put scripts/other/options.mjs 'const db = new Database("himmel-telemetry.db", { metadata: { readonly: true } });'
put scripts/other/w.py 'db = sqlite3.connect(
  "himmel-telemetry.db"
)'
put scripts/other/w.sh 'sqlite3 \
  "himmel-telemetry.db" "DELETE FROM x"'
put scripts/other/go.sh 'source scripts/telemetry/read.mjs'
lint
want "telemetry writable opens and gate references refused" 1
for f in scripts/state/w.cjs scripts/other/w.tsx scripts/other/w.py scripts/other/w.sh scripts/other/alias.mjs scripts/other/api.mjs scripts/other/options.mjs; do
    if has "TELEMETRY-DB-WRITE $f:"; then pass "telemetry $f found"; else fail "telemetry $f missing: $OUT"; fi
done
if has "TELEMETRY-GATE-ISOLATION scripts/other/go.sh:"; then pass "gate isolated"; else fail "gate not isolated: $OUT"; fi
mkroot
put scripts/other/r.cjs 'const db = new DatabaseSync(
  "himmel-telemetry.db",
  { readOnly: true }
);'
put scripts/other/r.tsx 'const db = new Database("himmel-telemetry.db", { readonly: true });'
put scripts/other/r.py 'db = sqlite3.connect("file:himmel-telemetry.db?mode=ro", uri=True)'
put scripts/other/r.sh 'sqlite3 -readonly "himmel-telemetry.db" "SELECT 1"'
put scripts/telemetry/w.mjs 'const db = new DatabaseSync("himmel-telemetry.db");'
lint
want "telemetry readonly and own writer permitted" 0
mkroot
put scripts/telemetry/w.mjs 'const db = new DatabaseSync("himmel-state.db");'
lint
want "telemetry does not exempt state DB opens" 1

CK=scripts/handover/chief-kit
GO=$CK/go.sh
READ='import { readStoreCoverage } from "../../../telemetry/read.mjs";'
gates() {
    local g
    mkroot
    for g in "$CK/ready-check.sh" "$GO" scripts/lib/go-gate.sh scripts/handover/merge-on-green.sh; do
        put "$g" 'echo gate'
    done
    put scripts/telemetry/read.mjs 'export const readStoreCoverage = () => 1;'
}
HERE_LINE='HERE="$(cd "$(dirname "$0")" && pwd)"'
closure_refuses() {
    lint
    if [ "$RC" -eq 1 ] && has "TELEMETRY-GATE-ISOLATION $2" && has "$GO -> "; then pass "$1"; else fail "$1 -> rc=$RC: $OUT"; fi
}

echo "== I3: gate closure positives =="
gates
put "$GO" "$HERE_LINE
. \"\$HERE/lib/a.sh\""
put "$CK/lib/a.sh" 'node lib/b.mjs'
put "$CK/lib/b.mjs" "$READ"
closure_refuses "I3 source, node, import chain is refused and named" "$CK/lib/b.mjs:1"
gates
put "$GO" 'HERE="$(CDPATH='\'''\'' cd -- "$(dirname "$0")" && pwd)"
. "$HERE/lib/a.sh"'
put "$CK/lib/a.sh" 'node lib/b.mjs'
put "$CK/lib/b.mjs" "$READ"
closure_refuses "I3 source behind a folder line with CDPATH cleared is followed" "$CK/lib/b.mjs:1"
for spelling in 'bash -c '\''. "$1"'\'' _ lib/a.sh' 'exec node lib/b.mjs' 'bash <<EOF
node lib/b.mjs
EOF'; do
    gates
    put "$GO" "$spelling"
    put "$CK/lib/a.sh" 'node lib/b.mjs'
    put "$CK/lib/b.mjs" "$READ"
    closure_refuses "I3 ${spelling%% *} edge is followed" "$CK/lib/b.mjs:1"
done
gates
put "$GO" 'python3 -I lib/c.py'
put "$CK/lib/c.py" 'import sibling'
put "$CK/lib/sibling.py" 'P = "scripts/telemetry/read.mjs"'
closure_refuses "I3 python sibling import is followed" "$CK/lib/sibling.py:1"
for spelling in 'export * from "./d.mjs";' 'const d = await import("./d.mjs");'; do
    gates
    put "$GO" 'node lib/b.mjs'
    put "$CK/lib/b.mjs" "$spelling"
    put "$CK/lib/d.mjs" "$READ"
    closure_refuses "I3 ${spelling%% *} is followed" "$CK/lib/d.mjs:1"
done
gates
rm "$R/scripts/lib/go-gate.sh"
lint
want "I3 a missing gate root fails" 1
if has "scripts/lib/go-gate.sh missing gate root"; then pass "I3 the missing root is named"; else fail "I3 missing root not named: $OUT"; fi

echo "== I3: fail closed =="
refused_unclassified() {
    gates
    put "$GO" "$2"
    lint
    if [ "$RC" -eq 1 ] && has "TELEMETRY-GATE-UNCLASSIFIED $GO:"; then pass "I3 $1 is unclassified"; else fail "I3 $1 -> rc=$RC: $OUT"; fi
}
refused_unclassified "a non-literal import()" 'node -e "import(x)"'
refused_unclassified "an unresolved source word" 'source "$X"'
refused_unclassified "eval" 'eval "$cmd"'
refused_unclassified "a variable in command position" '"$tool" run'
refused_unclassified "indirect expansion" 'echo "${!V}"'
refused_unclassified "a redirected anchor alias" 'HERE="$(cd "$(dirname "$0")" && pwd)"
HERE=/elsewhere
. "$HERE/lib/b.sh"'
refused_unclassified "a missing target" 'bash lib/nope.sh'
refused_unclassified "stdin fed to an interpreter" 'echo x | bash'
refused_unclassified "a wrapper function's interpreter argument" 'run_it bash "$x"'
refused_unclassified "a path in command position" './lib/x.sh'
refused_unclassified "an unresolved script handed to a variable command" '"${GH:-gh}" "$X/w.sh"
"$tool" "$X/w.sh"'
refused_unclassified "a default interpreter's unresolved script" '"${PY:-python3}" "$X"'
gates
put "$GO" 'echo "unterminated'
lint
want "I3 an unparseable file fails" 1
if has "TELEMETRY-GATE-UNCLASSIFIED $GO:1 parse failure:"; then pass "I3 the parse failure names go.sh"; else fail "I3 parse failure not named: $OUT"; fi

row() {
    mkdir -p "$R/scripts/lint"
    printf 'gate-edge\t%s\t%s\t%s\ttest\n' "$GO" "$1" "$2" > "$R/scripts/lint/telemetry-lint-allow.tsv"
}
gates
put "$GO" '"$tool" run'
row '"$tool"' -
lint
want "I3 an exact gate-edge row excepts the edge" 0
put "$GO" '"$tools" run'
lint
want "I3 changing the edge text by one character fails again" 1
gates
put "$GO" '. "$X"'
put "$CK/lib/b.mjs" "$READ"
row '. "$X"' "$CK/lib/b.mjs"
closure_refuses "I3 the targets of an exception row are still scanned" "$CK/lib/b.mjs:1"

echo "== I3: negatives =="
gates
put "$GO" "$HERE_LINE
python3 -I -c 'import json'
node -e 'console.log(1)'
. \"\$HERE/lib/a.sh\""
put "$CK/lib/a.sh" 'D="${0%/*}"
. "$D/z.sh"
"${GH_CMD:-gh}" pr view
GIT="${GIT:-git}"
"$GIT" status'
put "$CK/lib/z.sh" 'D="${0%/*}"
. "$D/a.sh"'
lint
want "I3 benign built-ins and default commands pass, and a helper cycle terminates" 0
put "$CK/lib/a.sh" "# node scripts/telemetry/read.mjs
echo 'node scripts/telemetry/nope.mjs'"
put "$CK/lib/z.sh" 'echo ok'
lint
if [ "$RC" -ne 1 ] || has "TELEMETRY-GATE-UNCLASSIFIED"; then fail "I3 comments and quoted data are not edges -> $OUT"; else pass "I3 comments and quoted data are not edges"; fi

echo "== I3: indirect spellings =="
gates
mkdir -p "$R/scripts/lint"
put "$GO" "$HERE_LINE
\"\$tool\" \"\$HERE/lib/a.sh\""
put "$CK/lib/a.sh" 'node lib/b.mjs'
put "$CK/lib/b.mjs" "$READ"
row '"$tool"' -
closure_refuses "I3 a script handed to an excepted variable command is followed" "$CK/lib/b.mjs:1"
for spelling in 'node --require ./lib/b.mjs -e 0' 'node -r ./lib/b.mjs -e 0' 'node --import=./lib/b.mjs -e 0' 'node -e "module.require('\''./lib/b.mjs'\'')"' \
    'node --experimental-loader=./lib/b.mjs -e 0' 'node --loader=./lib/b.mjs -e 0' 'NODE_OPTIONS=--experimental-loader=./lib/b.mjs node -e 0' \
    "node -e \"module['require']('./lib/b.mjs')\"" "node -e \"module?.require('./lib/b.mjs')\"" \
    "node -e \"module.require?.('./lib/b.mjs')\"" "node -e \"require?.('./lib/b.mjs')\""; do
    gates
    put "$GO" "$spelling"
    put "$CK/lib/b.mjs" "$READ"
    closure_refuses "I3 ${spelling% -e 0} is followed" "$CK/lib/b.mjs:1"
done
gates
put "$GO" 'python3 -I lib/c.py'
put "$CK/lib/c.py" 'import pkg.worker'
put "$CK/lib/pkg/__init__.py" 'P = "scripts/telemetry/read.mjs"'
put "$CK/lib/pkg/worker.py" 'x = 1'
closure_refuses "I3 a package initializer is scanned" "$CK/lib/pkg/__init__.py:1"
gates
put "$GO" 'python3 -m pkg'
put pkg/__main__.py 'x = 1'
lint
if [ "$RC" -eq 1 ] && has "TELEMETRY-GATE-UNCLASSIFIED $GO:"; then pass "I3 a tracked package run with -m is unclassified"; else fail "I3 python -m -> rc=$RC: $OUT"; fi
gates
put "$GO" 'cd /elsewhere
bash lib/b.sh'
put "$CK/lib/b.sh" 'echo ok'
lint
if [ "$RC" -eq 1 ] && has "TELEMETRY-GATE-UNCLASSIFIED $GO:2"; then pass "I3 a relative script after a directory change is unclassified"; else fail "I3 relative script after cd -> rc=$RC: $OUT"; fi

gates
put "$GO" "$HERE_LINE
bash lib/b.sh"
put "$CK/lib/b.sh" 'echo ok'
lint
want "I3 a cd inside a command substitution does not move the script" 0
gates
put "$GO" 'cd /elsewhere
python3 -m pkg'
lint
if [ "$RC" -eq 1 ] && has "TELEMETRY-GATE-UNCLASSIFIED $GO:2"; then pass "I3 a module run after a directory change is unclassified"; else fail "I3 -m after cd -> rc=$RC: $OUT"; fi
gates
put "$GO" 'node -r ./lib/setup -e 0'
put "$CK/lib/setup.js" "$READ"
closure_refuses "I3 an extensionless preload resolves" "$CK/lib/setup.js:1"
gates
put "$GO" 'node --import file:///elsewhere/x.mjs -e 0'
lint
if [ "$RC" -eq 1 ] && has "TELEMETRY-GATE-UNCLASSIFIED $GO:"; then pass "I3 a file URL preload is unclassified"; else fail "I3 file URL preload -> rc=$RC: $OUT"; fi

gates
put "$GO" 'node -r ./lib/setup -e 0'
put "$CK/lib/setup/package.json" '{"main":"real.js"}'
put "$CK/lib/setup/index.js" 'console.log(1)'
put "$CK/lib/setup/real.js" "$READ"
lint
if [ "$RC" -eq 1 ] && has "TELEMETRY-GATE-UNCLASSIFIED $GO:1"; then pass "I3 a package directory preload is unclassified"; else fail "I3 package preload -> rc=$RC: $OUT"; fi

gates
put "$GO" '[[ a ; b ]]'
if command -v timeout >/dev/null 2>&1; then
    OUT="$(timeout 60 bash "$LINT" --root "$R" 2>&1)"; RC=$?
else
    lint
fi
if [ "$RC" -eq 1 ] && has "TELEMETRY-GATE-UNCLASSIFIED $GO:1"; then pass "I3 an unexpected token inside [[ ]] is refused, not looped on"; else fail "I3 [[ ; ]] -> rc=$RC: $OUT"; fi
gates
put "$GO" "$HERE_LINE
. \"\$HERE/lib/a.sh\"
bash lib/b.sh"
put "$CK/lib/a.sh" 'D="${0%/*}"
. "$D/z.sh"'
put "$CK/lib/z.sh" 'cd /elsewhere'
put "$CK/lib/b.sh" 'echo ok'
lint
if [ "$RC" -eq 1 ] && has "TELEMETRY-GATE-UNCLASSIFIED $GO:3"; then pass "I3 a cd in a sourced script moves the caller"; else fail "I3 sourced cd -> rc=$RC: $OUT"; fi
put "$CK/lib/z.sh" 'x="$(cd /elsewhere && pwd)"
(cd /elsewhere)'
lint
want "I3 a subshell cd in a sourced script does not move the caller" 0

echo "== I3: CodeRabbit round 7 =="
unclassified_at() {
    lint
    if [ "$RC" -eq 1 ] && has "TELEMETRY-GATE-UNCLASSIFIED $2"; then pass "$1"; else fail "$1 -> rc=$RC: $OUT"; fi
}
for spelling in 'bash <<EOF < lib/x
echo ok
EOF' 'bash <<EOF <<<"$x"
echo ok
EOF' 'bash 3<<EOF
echo ok
EOF' 'bash <<EOF 0<lib/x
echo ok
EOF'; do
    refused_unclassified "stdin taken from ${spelling%%
*}" "$spelling"
done
gates
put "$GO" 'bash < lib/x <<EOF
eval "$cmd"
EOF'
unclassified_at "I3 a heredoc that wins stdin is scanned" "$GO:2"

gates
put "$GO" "$HERE_LINE
cd /elsewhere
. \"\$HERE/lib/a.sh\""
put "$CK/lib/a.sh" 'bash lib/b.sh'
put "$CK/lib/b.sh" 'echo ok'
unclassified_at "I3 a sourced script inherits the caller's directory change" "$CK/lib/a.sh:1"
gates
put "$GO" "$HERE_LINE
bash \"\$HERE/lib/a.sh\"
cd /elsewhere
. \"\$HERE/lib/a.sh\""
put "$CK/lib/a.sh" 'bash lib/b.sh'
put "$CK/lib/b.sh" 'echo ok'
unclassified_at "I3 a script already scanned is rescanned when sourced after cd" "$CK/lib/a.sh:1"

for stale in 'shift' 'set -- "$x"' 'set a b'; do
    gates
    put "$GO" "bash -c '$stale; . \"\$1\"' _ lib/a.sh"
    put "$CK/lib/a.sh" 'echo ok'
    unclassified_at "I3 $stale drops the positional binding" "$GO:1"
done
gates
put "$GO" "bash -c 'set -euo pipefail; . \"\$1\"' _ lib/a.sh"
put "$CK/lib/a.sh" 'echo ok'
lint
want "I3 set -euo pipefail keeps the positional binding" 0

gates
put "$GO" "trap 'bash lib/b.sh' EXIT
cd /elsewhere"
put "$CK/lib/b.sh" 'echo ok'
unclassified_at "I3 a trap path is judged after a later cd" "$GO:1"
gates
put "$GO" "trap 'bash lib/b.sh' EXIT
(cd /elsewhere)"
put "$CK/lib/b.sh" 'echo ok'
lint
want "I3 a subshell cd does not move a trap" 0

gates
put "$GO" 'python3 -v lib/c.py'
put "$CK/lib/c.py" 'P = "scripts/telemetry/read.mjs"'
closure_refuses "I3 python -v is verbose, the script is followed" "$CK/lib/c.py:1"
gates
put "$GO" 'python3 -V
node -v'
lint
want "I3 version flags stop the interpreter scan" 0

gates
put "$GO" 'node lib/b.mjs'
put "$CK/lib/b.mjs" 'import "file:///elsewhere/x.mjs";'
unclassified_at "I3 a file URL import is unclassified" "$CK/lib/b.mjs:1"

gates
put "$GO" 'node lib/b.mjs'
put "$CK/lib/b.mjs" 'require("./d");'
put "$CK/lib/d.mjs" 'export const x = 1;'
put "$CK/lib/d.js" 'x = 1'
unclassified_at "I3 two files an import could mean are ambiguous" "$CK/lib/b.mjs:1"
gates
put "$GO" 'node lib/b.mjs'
put "$CK/lib/b.mjs" 'import "./d";'
put "$CK/lib/d.ts" "$READ"
put "$CK/lib/d.json" '{}'
closure_refuses "I3 an import takes the code file over its data sibling" "$CK/lib/d.ts:1"
gates
put "$GO" 'node lib/b.mjs'
put "$CK/lib/b.mjs" 'require("./d");'
put "$CK/lib/d/package.json" '{"main":"real.js"}'
put "$CK/lib/d/index.js" 'x = 1'
unclassified_at "I3 a package directory import is unclassified" "$CK/lib/b.mjs:1"
gates
put "$GO" 'node lib/b.mjs'
put "$CK/lib/b.mjs" 'require("./d");'
put "$CK/lib/d" 'x = 1'
put "$CK/lib/d.mjs" 'export const x = 1;'
git init -q "$R" || { echo "cannot make the tracked fixture" >&2; exit 1; }
git -C "$R" add -A || { echo "cannot stage the tracked fixture" >&2; exit 1; }
git -C "$R" rm -q --cached "$CK/lib/d" || { echo "cannot untrack the fixture file" >&2; exit 1; }
unclassified_at "I3 an untracked file Node would load first is not swapped for a tracked one" "$CK/lib/b.mjs:1"

echo "== I3: CodeRabbit round 8 =="
gates
put "$GO" 'eval  "a  b"'
row 'eval "a  b"' -
lint
want "I3 spacing between words does not change a gate-edge row" 0
row 'eval "a b"' -
unclassified_at "I3 spacing inside a quoted operand changes the edge" "$GO:1"
gates
put "$GO" 'eval "$(f "a  b")"'
row 'eval "$(f "a b")"' -
unclassified_at "I3 spacing quoted inside a substitution changes the edge" "$GO:1"
for spelling in 'NODE_OPTIONS="--require ./lib/b.mjs" node -e 0' 'export NODE_OPTIONS=--import=./lib/b.mjs' 'env NODE_OPTIONS="-r ./lib/b.mjs" node -e 0' 'NODE_OPTIONS="-r ./lib/b.mjs"'; do
    gates
    put "$GO" "$spelling"
    put "$CK/lib/b.mjs" "$READ"
    closure_refuses "I3 ${spelling% node -e 0} preload is followed" "$CK/lib/b.mjs:1"
done
gates
put "$GO" 'NODE_OPTIONS="$X" node -e 0'
unclassified_at "I3 a non-literal NODE_OPTIONS is unclassified" "$GO:1"
gates
put "$GO" 'NODE_OPTIONS="--max-old-space-size=64 -r dotenv/config" node -e 0'
lint
want "I3 NODE_OPTIONS without a file preload passes" 0
gates
put "$GO" "bash -c 'cd /elsewhere; . \"\$1\"' _ lib/a.sh"
put "$CK/lib/a.sh" 'echo ok'
unclassified_at "I3 a relative positional is refused after a directory change" "$GO:1"
gates
put "$GO" "$HERE_LINE
bash -c 'cd /elsewhere; . \"\$1\"' _ \"\$HERE/lib/a.sh\""
put "$CK/lib/a.sh" 'echo ok'
lint
want "I3 an anchored positional survives a directory change" 0
for spelling in 'import importlib
importlib.import_module("sibling")' 'from importlib import import_module as load
load("sibling")' 'import importlib as il
il.import_module("sibling")' '__import__("sibling")'; do
    gates
    put "$GO" 'python3 -I lib/c.py'
    put "$CK/lib/c.py" "$spelling"
    put "$CK/lib/sibling.py" 'P = "scripts/telemetry/read.mjs"'
    closure_refuses "I3 ${spelling%%
*} dynamic import is followed" "$CK/lib/sibling.py:1"
done
gates
put "$GO" 'python3 -I lib/c.py'
put "$CK/lib/c.py" 'import importlib
importlib.import_module(name)'
unclassified_at "I3 a non-literal import_module is unclassified" "$CK/lib/c.py:2"

echo "== I3: CodeRabbit round 10 =="
gates
put "$GO" 'eval "a
b"'
row 'eval "a b"' -
unclassified_at "I3 a newline quoted in an operand changes the edge" "$GO:1"
row 'eval "a␤b"' -
lint
want "I3 a quoted newline is written as U+2424 in the row" 0
mkroot
put scripts/other/sub.sh 'x=${text//a/b}; program='\''import { openTelemetryWriter } from "../telemetry/db.mjs"; openTelemetryWriter()'\''
node -e "$program"'
lint
if [ "$RC" -eq 1 ] && has "TELEMETRY-DB-WRITE scripts/other/sub.sh:1"; then pass "I2 a shell // substitution does not hide a later writer program"; else fail "I2 shell // substitution -> rc=$RC: $OUT"; fi

echo "== I2: read-API imports =="
mkroot
put scripts/other/bracket.sh 'program='\''const db = await import("../telemetry/db.mjs"); db["openTelemetryWriter"]'\''
node -e "$program"'
lint
if [ "$RC" -eq 1 ] && has "TELEMETRY-DB-WRITE scripts/other/bracket.sh:1"; then pass "I2 a bracketed writer name in a shell program is reported"; else fail "I2 bracketed writer -> rc=$RC: $OUT"; fi
mkroot
put scripts/other/hint.sh 'echo "open the store with openTelemetryWriter from telemetry/db.mjs"'
lint
want "I2 a printed hint naming the writer passes" 0
mkroot
put scripts/other/v.sh "program='import { openTelemetryWriter } from \"../telemetry/db.mjs\"; openTelemetryWriter();'
node -e \"\$program\""
lint
want "I2 a writer API held in a shell string reports" 1
mkroot
put scripts/other/p.sh "node --print \"require('../telemetry/db.mjs')\""
lint
want "I2 node --print inline code is scanned" 1
apirefused() {
    mkroot
    put scripts/other/use.mjs "$2"
    lint
    if [ "$RC" -eq 1 ] && has "TELEMETRY-READ-API scripts/other/use.mjs:"; then pass "I2 $1 reports"; else fail "I2 $1 -> rc=$RC: $OUT"; fi
}
apirefused "a path-producing export" "import { telemetryPath } from '../telemetry/read.mjs';
const db = new DatabaseSync(telemetryPath());"
apirefused "a namespace import" "import * as t from '../telemetry/read.mjs';"
apirefused "require of db.mjs" "const d = require('../telemetry/db.mjs');"
apirefused "module['require'] of db.mjs" "const d = module['require']('../telemetry/db.mjs');"
apirefused "module?.require of db.mjs" "const d = module?.require('../telemetry/db.mjs');"
apirefused "load of an ingester" "const m = await load('scripts/telemetry/ingest-jsonl.mjs');"
apirefused "a star re-export" "export * from '../telemetry/read.mjs';"
apirefused "a non-literal import" "const m = await import('../telemetry/' + name);"
mkroot
put scripts/other/mixed.mjs 'const db = new DatabaseSync("himmel-telemetry.db", { readOnly: true, readOnly: false });'
lint
want "I2 mixed readonly and writable options report" 1
mkroot
put scripts/other/ok.mjs "import { readStoreCoverage, telemetryStoreExists, uiReadsTelemetry as ui } from '../telemetry/read.mjs';
// openTelemetryWriter lives in telemetry/db.mjs
/* import x from '../telemetry/db.mjs'; */
const s = 'openTelemetryWriter';"
lint
want "I2 read-API imports, comments and quoted mentions pass" 0
mkroot
put scripts/other/drv.sh "node --input-type=module <<'JS'
const { ingestJsonl } = await load('scripts/telemetry/ingest-jsonl.mjs');
JS"
lint
want "I2 an unlisted heredoc loader reports" 1
mkdir -p "$R/scripts/lint"
printf 'consumer\tscripts/other/drv.sh\ttest\n' > "$R/scripts/lint/telemetry-lint-allow.tsv"
lint
want "I2 a consumer row permits it" 0

echo "== I3: CodeRabbit round 9 =="
for spelling in "bash -c \$'true\\nbash lib/b.sh'" "bash -c \$'\\x62ash lib/b.sh'" "bash -c \$'\\142ash\\u0020lib/b.sh'"; do
    gates
    put "$GO" "$spelling"
    put "$CK/lib/b.sh" 'node lib/c.mjs'
    put "$CK/lib/c.mjs" "$READ"
    closure_refuses "I3 ${spelling} ANSI-C quoting is decoded" "$CK/lib/c.mjs:1"
done
for spelling in '../tele\x6detry/db.mjs' '../tele\u006detry/db.mjs' '../tele\u{6d}etry/db.mjs' '../tele\metry/db.mjs'; do
    apirefused "the escaped specifier $spelling" "const d = require('$spelling');"
done
gates
put "$GO" 'node lib/b.mjs'
put "$CK/lib/b.mjs" 'import "../../.././telemetry/read.mjs";'
closure_refuses "I3 a resolved path under scripts/telemetry/ is refused" "scripts/telemetry/read.mjs resolves"
gates
put "$CK/ready-check.sh" "$HERE_LINE
. \"\$HERE/../../shared/h.sh\""
put scripts/lib/go-gate.sh "$HERE_LINE
. \"\$HERE/../shared/h.sh\""
put scripts/shared/h.sh 'bash sub.sh'
put "$CK/sub.sh" 'echo ok'
put scripts/lib/sub.sh 'node ../telemetry/read.mjs'
lint
if [ "$RC" -eq 1 ] && has "TELEMETRY-GATE-ISOLATION scripts/lib/sub.sh:1"; then pass "I3 a shared helper is rescanned for a second caller"; else fail "I3 shared helper -> rc=$RC: $OUT"; fi
put scripts/lib/sub.sh 'echo ok'
put scripts/shared/h.sh 'bash sub.sh
cd /elsewhere'
lint
if [ "$RC" -ne 0 ] || has "TELEMETRY-GATE-UNCLASSIFIED scripts/shared/h.sh:1"; then fail "I3 a rescan does not apply a later cd to an earlier line -> $OUT"; else pass "I3 a rescan does not apply a later cd to an earlier line"; fi

echo "== I3: CodeRabbit: quoted writer access and the caller's working directory =="
for spelling in 't["openTelemetryWriter"]()' "t?.['backupTelemetryHistory']()" 't[ `openTelemetryWriter` ]()'; do
    mkroot
    put scripts/other/q.mjs "const t = await import('../telemetry/db.mjs');
$spelling;"
    lint
    if [ "$RC" -eq 1 ] && has "TELEMETRY-DB-WRITE scripts/other/q.mjs:2"; then pass "I3 $spelling is a writer call"; else fail "I3 $spelling -> rc=$RC: $OUT"; fi
done
gates
put "$GO" "cd scripts/other && node -e \"require('./x.js')\""
put "$CK/x.js" '1;'
put scripts/other/x.js 'require("../telemetry/read.mjs");'
lint
if [ "$RC" -eq 1 ] && has "TELEMETRY-GATE-UNCLASSIFIED $GO:1 relative import after a directory change"; then pass "I3 an inline require after cd is not resolved beside the gate"; else fail "I3 inline require after cd -> rc=$RC: $OUT"; fi
gates
put "$GO" 'cd scripts/other && python3 -c "import x"'
put "$CK/x.py" 'pass'
lint
if [ "$RC" -eq 1 ] && has "TELEMETRY-GATE-UNCLASSIFIED $GO:1 import after a directory change"; then pass "I3 an inline python import after cd is not resolved beside the gate"; else fail "I3 inline import after cd -> rc=$RC: $OUT"; fi
gates
put "$GO" 'cd scripts/other && python3 -c "import json"'
lint
want "I3 an inline stdlib import after cd passes" 0
gates
put "$GO" "cd scripts/other && python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); import x' d"
put "$CK/x.py" 'pass'
lint
want "I3 an inline import from a path the program inserts passes after cd" 0
gates
put "$GO" "node -e \"require('./x.js')\""
put "$CK/x.js" '1;'
put x.js 'require("./scripts/telemetry/read.mjs");'
closure_refuses "I3 an inline require is also tried from the repo root" "x.js:1"
gates
put "$CK/ready-check.sh" "$HERE_LINE
cd /elsewhere
bash \"\$HERE/child.sh\""
put "$CK/child.sh" 'node x.mjs'
put "$CK/x.mjs" '1;'
lint
if [ "$RC" -eq 1 ] && has "TELEMETRY-GATE-UNCLASSIFIED $CK/child.sh:1 relative path after a directory change"; then pass "I3 an executed child shell inherits the caller's cd"; else fail "I3 child shell after cd -> rc=$RC: $OUT"; fi

echo "== I3: judge j12553s6b classifier gaps =="
for spelling in 'env -C lib node ./b.mjs' 'env -Clib node ./b.mjs' 'env --chdir lib node ./b.mjs' 'env --chdir=lib node ./b.mjs' 'env -C . env -C lib node ./b.mjs'; do
    gates
    put "$GO" "$spelling"
    put "$CK/b.mjs" '1;'
    put "$CK/lib/b.mjs" "$READ"
    closure_refuses "I3 ${spelling} resolves the script against the changed directory" "$CK/lib/b.mjs:1"
done
gates
put "$GO" 'env -C "$D" node ./b.mjs'
put "$CK/b.mjs" '1;'
lint
if [ "$RC" -eq 1 ] && has "TELEMETRY-GATE-UNCLASSIFIED $GO:1 relative path after a directory change"; then pass "I3 an env -C directory the lint cannot resolve fails closed"; else fail "I3 dynamic env -C -> rc=$RC: $OUT"; fi
gates
put "$GO" "$HERE_LINE
env -C \"\$D\" bash \"\$HERE/child.sh\""
put "$CK/child.sh" 'node x.mjs'
put "$CK/x.mjs" '1;'
lint
if [ "$RC" -eq 1 ] && has "TELEMETRY-GATE-UNCLASSIFIED $CK/child.sh:1 relative path after a directory change"; then pass "I3 a child shell inherits an unresolvable env -C directory"; else fail "I3 child shell after dynamic env -C -> rc=$RC: $OUT"; fi
gates
put "$GO" 'python3 -I lib/c.py'
put "$CK/lib/c.py" 'import sys
sys.path.insert(0, sys.argv[1])
import x'
lint
if [ "$RC" -eq 1 ] && has "TELEMETRY-GATE-UNCLASSIFIED $CK/lib/c.py:3 import after a computed sys.path entry"; then pass "I3 an import behind a computed sys.path entry fails closed"; else fail "I3 computed sys.path import -> rc=$RC: $OUT"; fi
gates
put "$GO" 'env -C lib node ./b.mjs'
put "$CK/b.mjs" "$READ"
put "$CK/lib/b.mjs" '1;'
lint
want "I3 env -C does not follow the same-named file outside its directory (CONTROL)" 0
gates
put "$GO" 'cat <<EOF
`node lib/b.mjs`
EOF'
put "$CK/lib/b.mjs" "$READ"
closure_refuses "I3 a backtick substitution in an unquoted heredoc is followed" "$CK/lib/b.mjs:1"
gates
put "$GO" "cat <<'EOF'
\`node lib/b.mjs\`
EOF"
put "$CK/lib/b.mjs" "$READ"
lint
want "I3 a backtick in a quoted heredoc is text (CONTROL)" 0
gates
put "$GO" 'cat <<EOF
\`node lib/b.mjs\`
EOF'
put "$CK/lib/b.mjs" "$READ"
lint
want "I3 an escaped backtick in an unquoted heredoc is text (CONTROL)" 0
evalrefused() {
    mkroot
    put scripts/other/e.sh "$2"
    lint
    if [ "$RC" -eq 1 ] && has "TELEMETRY-READ-API scripts/other/e.sh:"; then pass "I2 $1 reports"; else fail "I2 $1 -> rc=$RC: $OUT"; fi
}
evalrefused "attached --eval=" "node --eval=\"import('../telemetry/db.mjs')\""
evalrefused "attached --print=" "node --print=\"import('../telemetry/db.mjs')\""
evalrefused "attached -e" "node -e\"import('../telemetry/db.mjs')\""
evalrefused "attached -p" "node -p\"import('../telemetry/db.mjs')\""
evalrefused "combined -pe" "node -pe \"import('../telemetry/db.mjs')\""
mkroot
put scripts/other/e.sh "node --eval=\"console.log(1)\""
lint
want "I2 an attached eval without a telemetry import passes (CONTROL)" 0
apirefused "a nested object default in a destructured import" "const { privateHelper = {} } = await import('../telemetry/read.mjs');"
apirefused "a renamed private export with a nested default" "const { readStoreCoverage = {}, privateHelper: ok = [] } = await import('../telemetry/read.mjs');"
apirefused "a private export after a call default" "const { readStoreCoverage = f({ a: 1 }), privateHelper } = await import('../telemetry/read.mjs');"
mkroot
put scripts/other/use.mjs "const { readStoreCoverage = {}, uiReadsTelemetry: ui = (() => 1)() } = await import('../telemetry/read.mjs');"
lint
want "I2 allowlisted names with nested defaults pass (CONTROL)" 0

echo "== I3: judge j12553s6c classifier gaps =="
for spelling in 'env -C"$DIR" node lib/b.mjs' 'env --chdir="$DIR" node lib/b.mjs' 'env -iC"$DIR" node lib/b.mjs'; do
    gates
    put "$GO" "$spelling"
    put "$CK/lib/b.mjs" "$READ"
    lint
    if [ "$RC" -eq 1 ] && has "TELEMETRY-GATE-UNCLASSIFIED $GO:1 relative path after a directory change"; then pass "I3 ${spelling} fails closed on the unresolved directory"; else fail "I3 ${spelling} -> rc=$RC: $OUT"; fi
done
apirefused "a computed destructuring key" "const { readStoreCoverage = {}, ['privateHelper']: hidden = {} } = await import('../telemetry/read.mjs');"
apirefused "a rest binding that captures every other export" "const { readStoreCoverage = {}, ...uiReadsTelemetry } = await import('../telemetry/read.mjs');"
mkroot
put scripts/other/e.sh "node app.mjs --eval=\"import('../telemetry/db.mjs')\""
lint
want "I2 an application argument after the script is not node's eval flag (CONTROL)" 0
mkroot
put scripts/other/e.sh "node --require ./pre.js --eval=\"import('../telemetry/db.mjs')\""
lint
want "I2 an eval flag after a value-taking option still reports" 1
mkroot
put scripts/other/e.sh "node -- --eval=\"import('../telemetry/db.mjs')\""
lint
want "I2 an argument after -- is not node's eval flag (CONTROL)" 0

echo "== I3: judge j12553s6d classifier gaps =="
gates
put "$GO" 'env "-${opt}" bash ./check.sh'
put "$CK/check.sh" 'echo ok'
lint
if [ "$RC" -eq 1 ] && has "TELEMETRY-GATE-UNCLASSIFIED $GO:1 relative path after a directory change"; then pass "I3 a quoted dynamic env option fails closed"; else fail "I3 quoted dynamic env option -> rc=$RC: $OUT"; fi
mkroot
put scripts/other/e.sh "node --title worker -e \"require('../telemetry/db.mjs')\""
lint
if [ "$RC" -eq 1 ] && has "TELEMETRY-READ-API scripts/other/e.sh:"; then pass "I2 an eval flag after --title worker reports"; else fail "I2 --title worker -> rc=$RC: $OUT"; fi
mkroot
put scripts/other/e.sh "bun --cwd sub --define X=1 -e \"require('../telemetry/db.mjs')\""
lint
if [ "$RC" -eq 1 ] && has "TELEMETRY-READ-API scripts/other/e.sh:"; then pass "I2 an eval flag after bun value flags reports"; else fail "I2 bun value flags -> rc=$RC: $OUT"; fi
mkroot
put scripts/other/e.sh "node \"--conditions=\$COND\" -e \"require('../telemetry/db.mjs')\""
lint
if [ "$RC" -eq 1 ] && has "TELEMETRY-READ-API scripts/other/e.sh:"; then pass "I2 an eval flag after a quoted dynamic option reports"; else fail "I2 quoted dynamic option -> rc=$RC: $OUT"; fi

echo "== I3: judge j12553s6e classifier gaps =="
for spelling in "node \"--\${opt}\" -e \"require('../telemetry/db.mjs')\"" "node --use-openssl-ca -e \"require('../telemetry/db.mjs')\"" "node --input_type commonjs -e \"require('../telemetry/db.mjs')\"" "node --max_old_space_size=4096 --eval=\"require('../telemetry/db.mjs')\""; do
    mkroot
    put scripts/other/e.sh "$spelling"
    lint
    if [ "$RC" -eq 1 ] && has "TELEMETRY-READ-API scripts/other/e.sh:"; then pass "I2 ${spelling%% -e*} reaches the eval flag"; else fail "I2 ${spelling} -> rc=$RC: $OUT"; fi
done

echo "== I3: judge j12553s6f classifier gap =="
for spelling in "node \"--\${opt}\" \"require('../telemetry/db.mjs')\"" "node \"--\${opt}=require('../telemetry/db.mjs')\"" "node \"--\${opt}\" worker -e \"require('../telemetry/db.mjs')\""; do
    mkroot
    put scripts/other/e.sh "$spelling"
    lint
    if [ "$RC" -eq 1 ] && has "TELEMETRY-READ-API scripts/other/e.sh:"; then pass "I2 ${spelling%%require*} payload is inspected"; else fail "I2 ${spelling} -> rc=$RC: $OUT"; fi
done
mkroot
put scripts/other/e.sh "node \"--\${opt}\" worker app.mjs"
lint
want "I2 a dynamic option with a benign operand passes (CONTROL)" 0

echo "== I3: judge j12553s6h classifier gaps =="
mkroot
put scripts/other/e.sh "node \"--\${opt}=worker\" app.mjs --eval=\"require('../telemetry/db.mjs')\""
lint
want "I2 an application argument after a dynamic option with an attached value passes (CONTROL)" 0
for spelling in "node --print -e \"require('../telemetry/db.mjs')\"" "node -p --eval=\"require('../telemetry/db.mjs')\"" "node -p -e \"require('../telemetry/db.mjs')\"" "node --print --eval \"require('../telemetry/db.mjs')\"" "node -e -p \"require('../telemetry/db.mjs')\""; do
    mkroot
    put scripts/other/e.sh "$spelling"
    lint
    if [ "$RC" -eq 1 ] && has "TELEMETRY-READ-API scripts/other/e.sh:"; then pass "I2 ${spelling%%require*} is inspected"; else fail "I2 ${spelling} -> rc=$RC: $OUT"; fi
done

echo "== I3: judge j12553s6i classifier gap =="
for spelling in "node --print --title worker -e \"require('../telemetry/db.mjs')\"" "node -p --title worker -e \"require('../telemetry/db.mjs')\"" "node -p \"-require('../telemetry/db.mjs')\"" "node --print -r ./pre.js --eval=\"require('../telemetry/db.mjs')\""; do
    mkroot
    put scripts/other/e.sh "$spelling"
    lint
    if [ "$RC" -eq 1 ] && has "TELEMETRY-READ-API scripts/other/e.sh:"; then pass "I2 ${spelling%%require*} is inspected"; else fail "I2 ${spelling} -> rc=$RC: $OUT"; fi
done
mkroot
put scripts/other/e.sh 'node --print "console.log(1)" app.mjs'
lint
want "I2 --print with a plain body and a script passes (CONTROL)" 0

echo "== I3: judge j12553s6j runtime option tables =="
for spelling in "node --print -c app.mjs --eval=\"require('../telemetry/db.mjs')\"" "node -c app.mjs --eval=\"require('../telemetry/db.mjs')\"" "node -F app.mjs --eval=\"require('../telemetry/db.mjs')\"" "bun --elide-lines 5 app.mjs --eval=\"require('../telemetry/db.mjs')\""; do
    mkroot
    put scripts/other/e.sh "$spelling"
    lint
    want "I2 ${spelling%%--eval*} leaves the application's argument alone (CONTROL)" 0
done
for spelling in "bun -c bunfig.toml -e \"require('../telemetry/db.mjs')\"" "bun --elide-lines 5 -e \"require('../telemetry/db.mjs')\"" "node --title worker -e \"require('../telemetry/db.mjs')\""; do
    mkroot
    put scripts/other/e.sh "$spelling"
    lint
    if [ "$RC" -eq 1 ] && has "TELEMETRY-READ-API scripts/other/e.sh:"; then pass "I2 ${spelling%%-e \"*} reaches the eval flag"; else fail "I2 ${spelling} -> rc=$RC: $OUT"; fi
done

echo "== C-1417: JS and Python subprocesses, attached --eval= =="
SPAWN_CHILD='cat scripts/telemetry/read.mjs'
js_spawn_refused() {
    gates
    put "$GO" 'node lib/a.mjs'
    put "$CK/lib/a.mjs" "$2"
    put "$CK/lib/child.sh" "$SPAWN_CHILD"
    put "$CK/lib/child.mjs" "$READ"
    closure_refuses "C-1417 $1 is followed" "$3"
}
js_spawn_refused "cp.spawnSync" "const cp = require('child_process'); cp.spawnSync('bash', ['./child.sh']);" "$CK/lib/child.sh:1"
js_spawn_refused "import { spawn } from node:child_process" "import { spawn } from 'node:child_process'; spawn('bash', ['./child.sh']);" "$CK/lib/child.sh:1"
js_spawn_refused "destructured execFileSync" "const { execFileSync } = require('child_process'); execFileSync('bash', ['./child.sh']);" "$CK/lib/child.sh:1"
js_spawn_refused "namespace import execFile" "import * as cp from 'child_process'; cp.execFile('bash', ['./child.sh']);" "$CK/lib/child.sh:1"
js_spawn_refused "inline require execSync" "require('child_process').execSync('bash ./child.sh');" "$CK/lib/child.sh:1"
js_spawn_refused "destructured exec" "const { exec } = require('child_process'); exec('bash ./child.sh');" "$CK/lib/child.sh:1"
js_spawn_refused "renamed destructured spawn" "const { spawn: run } = require('child_process'); run('bash', ['./child.sh']);" "$CK/lib/child.sh:1"
js_spawn_refused "spawn of process.execPath" "const { spawn } = require('child_process'); spawn(process.execPath, ['./child.mjs']);" "$CK/lib/child.mjs:1"
js_spawn_refused "fork" "const { fork } = require('child_process'); fork('./child.mjs');" "$CK/lib/child.mjs:1"
js_spawn_refused "spawn with shell: true" "const { spawn } = require('child_process'); spawn('bash ./child.sh', { shell: true });" "$CK/lib/child.sh:1"
gates
put "$GO" 'node lib/a.mjs'
put "$CK/lib/a.mjs" "const { spawn } = require('child_process'); spawn('bash', ['./tele.sh']);"
put scripts/telemetry/real.sh 'echo real'
ln -s ../../../telemetry/real.sh "$R/$CK/lib/tele.sh" || die "symlink"
closure_refuses "C-1417 a spawned script behind a symlink into telemetry is followed" "$CK/lib/tele.sh resolves under scripts/telemetry/"
js_spawn_unclassified() {
    gates
    put "$GO" 'node lib/a.mjs'
    put "$CK/lib/a.mjs" "$2"
    lint
    if [ "$RC" -eq 1 ] && has "TELEMETRY-GATE-UNCLASSIFIED $CK/lib/a.mjs:"; then pass "C-1417 $1 is unclassified"; else fail "C-1417 $1 -> rc=$RC: $OUT"; fi
}
js_spawn_unclassified "a dynamic spawn script" "const { spawn } = require('child_process'); spawn('bash', [process.argv[2], 'telemetry']);"
js_spawn_unclassified "a dynamic spawn command" "const { spawnSync } = require('child_process'); spawnSync(process.argv[2], ['telemetry']);"
js_spawn_unclassified "a dynamic exec string" "const cp = require('child_process'); cp.execSync(process.argv[2] + ' telemetry');"
js_spawn_unclassified "a template exec string" 'const { execSync } = require("child_process"); execSync(`bash ${process.argv[2]} telemetry`);'
js_spawn_unclassified "spread arguments to node" "const { execFileSync } = require('child_process'); execFileSync('node', [...process.argv.slice(2), 'telemetry']);"
js_spawn_unclassified "a literal cwd moves a relative helper" "const { spawnSync } = require('child_process'); spawnSync('bash', ['./child.sh'], { cwd: 'lib' });"
js_spawn_refused "a fixed script with a dynamic trailing argument" "const { spawnSync } = require('child_process'); spawnSync('bash', ['./child.sh', process.argv[2]]);" "$CK/lib/child.sh:1"
js_spawn_refused "cwd undefined keeps the working directory" "const { spawnSync } = require('child_process'); spawnSync('bash', ['./child.sh'], { cwd: undefined });" "$CK/lib/child.sh:1"
js_spawn_unclassified "a cwd expression that starts with null" "const { spawnSync } = require('child_process'); spawnSync('bash', ['./child.sh'], { cwd: null == process.argv[2] ? 'lib' : process.argv[2] });"
js_spawn_refused "a pre-quoted shell: true argument" "const { spawn } = require('child_process'); spawn('bash', ['-c', \"'bash ./child.sh'\"], { shell: true });" "$CK/lib/child.sh:1"
js_spawn_ok() {
    gates
    put "$GO" 'node lib/a.mjs'
    put "$CK/lib/a.mjs" "$2"
    put "$CK/lib/ok.mjs" 'console.log(1);'
    put "$CK/lib/ok.sh" 'echo ok'
    put "$CK/lib/loose.sh" 'bash "$UNSET"'
    lint
    want "C-1417 $1 passes (CONTROL)" 0
}
js_spawn_ok "a non-telemetry git spawn" "const { spawnSync } = require('child_process'); spawnSync('git', ['status']);"
js_spawn_ok "a git spawn with a dynamic argument list" "const { spawnSync } = require('child_process'); spawnSync('git', process.argv.slice(2));"
js_spawn_ok "a dynamic spawn that never names telemetry (the documented ceiling)" "const { spawn } = require('child_process'); spawn('bash', [process.argv[2]]);"
js_spawn_ok "a clean node child" "const { execFileSync } = require('child_process'); execFileSync('node', ['./ok.mjs']);"
js_spawn_ok "a clean shell child" "const { exec } = require('child_process'); exec('bash ./ok.sh');"
js_spawn_ok "RegExp.exec is not a subprocess" "const cp = require('child_process'); /a/.exec('a'); const re = /b/; re.exec('b');"
js_spawn_ok "a dynamic exec in a file that never loads child_process" "const run = (x) => x.exec(process.argv[2]);"
py_spawn_refused() {
    gates
    put "$GO" 'python3 -I lib/a.py'
    put "$CK/lib/a.py" "$2"
    put "$CK/lib/child.sh" "$SPAWN_CHILD"
    closure_refuses "C-1417 python $1 is followed" "$CK/lib/child.sh:1"
}
py_spawn_refused "subprocess.run" "import subprocess
subprocess.run(['bash', './child.sh'])"
py_spawn_refused "subprocess.Popen" "import subprocess
subprocess.Popen(['bash', './child.sh'])"
py_spawn_refused "subprocess.check_output" "import subprocess
subprocess.check_output(['bash', './child.sh'])"
py_spawn_refused "subprocess.call" "import subprocess
subprocess.call(('bash', './child.sh'))"
py_spawn_refused "subprocess.check_call" "import subprocess
subprocess.check_call(['bash', './child.sh'])"
py_spawn_refused "from subprocess import run" "from subprocess import run as go
go(['bash', './child.sh'])"
py_spawn_refused "import subprocess as sp" "import subprocess as sp
sp.run(['bash', './child.sh'])"
py_spawn_refused "shell=True string" "import subprocess
subprocess.run('bash ./child.sh', shell=True)"
py_spawn_refused "sys.executable child" "import subprocess, sys
subprocess.run([sys.executable, './child.sh'])"
py_spawn_unclassified() {
    gates
    put "$GO" 'python3 -I lib/a.py'
    put "$CK/lib/a.py" "$2"
    lint
    if [ "$RC" -eq 1 ] && has "TELEMETRY-GATE-UNCLASSIFIED $CK/lib/a.py:"; then pass "C-1417 python $1 is unclassified"; else fail "C-1417 python $1 -> rc=$RC: $OUT"; fi
}
py_spawn_unclassified "a dynamic command" "import subprocess, sys
subprocess.run([sys.argv[1], 'telemetry'])"
py_spawn_unclassified "a dynamic script for bash" "import subprocess, sys
subprocess.Popen(['bash', sys.argv[1], 'telemetry'])"
py_spawn_unclassified "a dynamic shell string" "import subprocess, sys
subprocess.run(sys.argv[1] + ' telemetry', shell=True)"
py_spawn_unclassified "a literal cwd moves a relative helper" "import subprocess
subprocess.run(['bash', './child.sh'], cwd='lib')"
py_spawn_refused "cwd=None keeps the working directory" "import subprocess
subprocess.run(['bash', './child.sh'], cwd=None)"
py_spawn_refused "a fixed script with a dynamic trailing argument" "import subprocess, sys
subprocess.run(['bash', './child.sh', sys.argv[1]])"
py_spawn_unclassified "an f-string command" "import subprocess, sys
subprocess.check_output(f'bash {sys.argv[1]} telemetry', shell=True)"
py_spawn_ok() {
    gates
    put "$GO" 'python3 -I lib/a.py'
    put "$CK/lib/a.py" "$2"
    put "$CK/lib/ok.sh" 'echo ok'
    lint
    want "C-1417 python $1 passes (CONTROL)" 0
}
py_spawn_ok "a git call" "import subprocess
subprocess.run(['git', 'status'], check=True)"
py_spawn_ok "a dynamic command that never names telemetry (the documented ceiling)" "import subprocess, sys
subprocess.run([sys.argv[1]])"
py_spawn_ok "a clean shell child" "import subprocess
subprocess.run(['bash', './ok.sh'])"
py_spawn_ok "a git call with a dynamic argument list" "import subprocess, sys
subprocess.run(['git'] + sys.argv[1:])"
py_spawn_ok "an unrelated .run method" "class X:
    def run(self, a): return a
X().run(['bash', 'nope.sh'])"
echo "== C-1417: computed child paths, working-directory variants and import forms =="
CP="const cp = require('child_process'); const path = require('path'); const { spawnSync } = require('child_process');"
js_spawn_refused "a const script path" "$CP const S = './child.sh'; spawnSync('bash', [S]);" "$CK/lib/child.sh:1"
js_spawn_refused "path.join(__dirname, ...)" "$CP spawnSync('bash', [path.join(__dirname, 'child.sh')]);" "$CK/lib/child.sh:1"
js_spawn_refused "a const bound to path.join" "$CP const D = __dirname; const S = path.join(D, 'child.sh'); spawnSync('bash', [S, process.argv[2]]);" "$CK/lib/child.sh:1"
js_spawn_refused "a const argument list" "$CP const A = [path.resolve(__dirname, 'child.sh')]; spawnSync('bash', A);" "$CK/lib/child.sh:1"
js_spawn_refused "an ES module URL path" "import { spawn } from 'node:child_process'; spawn('bash', [fileURLToPath(new URL('./child.sh', import.meta.url))]);" "$CK/lib/child.sh:1"
js_spawn_refused "a bash -c body before a dynamic argument" "$CP spawnSync('bash', ['-c', 'bash ./child.sh \"\$@\"', '_', process.argv[2]]);" "$CK/lib/child.sh:1"
js_spawn_refused "promisify(cp.execFile)" "$CP const run = promisify(cp.execFile); run('bash', ['./child.sh']);" "$CK/lib/child.sh:1"
js_spawn_refused "a member destructured from the module" "const cp = require('child_process'); const { spawnSync: go } = cp; go('bash', ['./child.sh']);" "$CK/lib/child.sh:1"
moved_refused() {
    gates
    put "$GO" "$1"
    put "$CK/lib/a.${3}" "$2"
    put "$CK/lib/child.sh" 'echo ok'
    lint
    if [ "$RC" -eq 1 ] && has "relative path after a directory change"; then pass "C-1417 $4 moves a relative child"; else fail "C-1417 $4 -> rc=$RC: $OUT"; fi
}
moved_refused 'node lib/a.mjs' "$CP const cwd = process.argv[2]; spawnSync('bash', ['./child.sh'], { cwd });" mjs "a {cwd} shorthand"
moved_refused 'node lib/a.mjs' "$CP const o = { cwd: 'lib' }; spawnSync('bash', ['./child.sh'], o);" mjs "an options variable with cwd"
moved_refused 'node lib/a.mjs' "$CP const o = {}; o.cwd = 'lib'; spawnSync('bash', ['./child.sh'], o);" mjs "an options variable given a cwd later"
moved_refused 'node lib/a.mjs' "$CP const o = { cwd: 'lib' }; spawnSync('bash', ['./child.sh'], { ...o });" mjs "a spread options object with cwd"
moved_refused 'node lib/a.mjs' "$CP spawnSync('bash', ['-c', 'bash ./child.sh go', '_', process.argv[2]], { cwd: 'lib' });" mjs "a cwd option on a bash -c body before a dynamic argument"
moved_refused 'python3 -I lib/a.py' "import subprocess, sys
subprocess.run(['bash', '-c', 'bash ./child.sh go', '_', sys.argv[1]], cwd='lib')" py "a Python cwd on a bash -c body before a dynamic argument"
js_spawn_refused "the first of two constant fallbacks" "$CP const S = './child.sh' || './ok.sh'; spawnSync('bash', [S]);" "$CK/lib/child.sh:1"
js_spawn_refused "a child used before its variable is reassigned" "$CP let S = './child.sh'; spawnSync('bash', [S]); S = './ok.sh';" "$CK/lib/child.sh:1"
js_spawn_refused "a constant after an unknown value" "$CP const S = given ?? './child.sh'; spawnSync('bash', [S]);" "$CK/lib/child.sh:1"
unclassified_refused() {
    gates
    put "$GO" "$1"
    put "$CK/lib/a.${3}" "$2"
    lint
    if [ "$RC" -eq 1 ] && has "TELEMETRY-GATE-UNCLASSIFIED $CK/lib/a.${3}:" && has "non-literal subprocess command"; then pass "C-1417 $4 is refused"; else fail "C-1417 $4 -> rc=$RC: $OUT"; fi
}
unclassified_refused 'python3 -I lib/a.py' "import os, subprocess
subprocess.run(os.environ.get('TELEMETRY_CMD') or 'true', shell=True)" py "a Python telemetry command with a constant fallback"
unclassified_refused 'node lib/a.mjs' "$CP function f(telemetryCmd) { cp.execSync(telemetryCmd ?? 'true'); }" mjs "a JavaScript telemetry command with a constant fallback"
unclassified_refused 'node lib/a.mjs' "$CP let telemetryCmd = 'true'; telemetryCmd = build(); cp.execSync(telemetryCmd);" mjs "a reassigned JavaScript telemetry command"
unclassified_refused 'python3 -I lib/a.py' "import subprocess
telemetry_cmd = 'true'
def go(telemetry_cmd):
    subprocess.run(telemetry_cmd, shell=True)" py "a Python parameter shadowing a telemetry constant"
unclassified_refused 'node lib/a.mjs' "$CP cp.execSync(build(telemetryCmd));" mjs "a built telemetry command (CONTROL)"
join_refused() {
    gates
    put "$GO" "$1"
    put "$CK/lib/a.${3}" "$2"
    lint
    if [ "$RC" -eq 1 ] && has "TELEMETRY-GATE-ISOLATION $CK/lib/a.${3}:"; then pass "C-1417 $4 is refused"; else fail "C-1417 $4 -> rc=$RC: $OUT"; fi
}
join_refused 'node lib/a.mjs' "const p = path.join(D, '..', 'telemetry', 'x.db');" mjs "a segmented path.join into telemetry"
join_refused 'python3 -I lib/a.py' "from pathlib import Path
p = Path(D) / '..' / 'telemetry' / 'x.db'" py "a Python slash chain into telemetry"
join_refused 'python3 -I lib/a.py' "import os
p = os.path.join(D, '..', 'telemetry', 'x.db')" py "a segmented os.path.join into telemetry"
js_spawn_ok "a computed clean child" "$CP spawnSync('bash', [path.join(__dirname, 'ok.sh')]);"
js_spawn_ok "a computed child with its own unresolved words" "$CP spawnSync('bash', [path.join(__dirname, 'loose.sh')]);"
js_spawn_ok "a bash -c body that sources a positional path" "$CP spawnSync('bash', ['-c', '. \"\$1/x.sh\"', '_', process.argv[2]]);"
js_spawn_ok "a {cwd} shorthand on a plain git call" "$CP const cwd = process.argv[2]; spawnSync('git', ['status'], { cwd });"
js_spawn_ok "an options variable without cwd" "$CP const o = { encoding: 'utf8' }; spawnSync('bash', ['./ok.sh'], o);"
py_spawn_refused "a named script path" "import subprocess
S = './child.sh'
subprocess.run(['bash', S])"
py_spawn_refused "a shell command joined from two strings" "import subprocess
subprocess.run('echo ready' + ' && bash ./child.sh', shell=True)"
py_spawn_refused "a child after an optional empty flag list" "import subprocess
subprocess.run(['bash'] + (flags or []) + ['./child.sh'])"
py_spawn_refused "the first of two constant fallbacks" "import subprocess
S = './child.sh' or './ok.sh'
subprocess.run(['bash', S])"
py_spawn_refused "a Path(__file__) child" "import subprocess
from pathlib import Path
HERE = Path(__file__).resolve().parent
subprocess.run(['bash', str(HERE / 'child.sh'), x])"
py_spawn_refused "an os.path.join child" "import os, subprocess
D = os.path.dirname(os.path.abspath(__file__))
cmd = ['bash', os.path.join(D, 'child.sh')]
subprocess.run(cmd)"
py_spawn_refused "from subprocess import *" "from subprocess import *
run(['bash', './child.sh'])"
py_spawn_refused "os.execvp" "import os
os.execvp('bash', ['bash', './child.sh'])"
py_spawn_refused "os.execl" "import os
os.execl('/bin/bash', 'bash', './child.sh')"
py_spawn_refused "shell=True with a list" "import subprocess
subprocess.run(['bash ./child.sh'], shell=True)"
py_spawn_refused "a bash -c body before a dynamic argument" "import subprocess, sys
subprocess.run(['bash', '-c', 'bash ./child.sh \"\$@\"', '_', sys.argv[1]])"
moved_refused 'python3 -I lib/a.py' "import subprocess
kw = {'cwd': 'lib'}
subprocess.run(['bash', './child.sh'], **kw)" py "**kwargs carrying cwd"
py_spawn_ok "**kwargs without cwd" "import subprocess
kw = {'check': True}
subprocess.run(['bash', './ok.sh'], **kw)"
py_spawn_ok "a bash -c body that sources a positional path" "import subprocess, sys
subprocess.run(['bash', '-c', '. \"\$1/x.sh\"', '_', sys.argv[1]])"
gates
put "$GO" 'node --eval=0 lib/b.mjs'
put "$CK/lib/b.mjs" "$READ"
closure_refuses "C-1417 --eval=<code> still scans the trailing script" "$CK/lib/b.mjs:1"
for spelling in "--eval='require(\"./lib/c.js\")'" "--print='require(\"./lib/c.js\")'" "-e='require(\"./lib/c.js\")'"; do
    gates
    put "$GO" "node $spelling"
    put "$CK/lib/c.js" "$READ"
    closure_refuses "C-1417 attached ${spelling%%=*} code is scanned" "$CK/lib/c.js:1"
    gates
    put "$GO" "node $spelling lib/b.mjs"
    put "$CK/lib/c.js" '1;'
    put "$CK/lib/b.mjs" "$READ"
    closure_refuses "C-1417 attached ${spelling%%=*} also scans the trailing script" "$CK/lib/b.mjs:1"
done
gates
put "$GO" "node --eval 'require(\"./lib/c.js\")' lib/b.mjs"
put "$CK/lib/c.js" '1;'
put "$CK/lib/b.mjs" "$READ"
closure_refuses "C-1417 spaced --eval <code> still scans the trailing script" "$CK/lib/b.mjs:1"
gates
put "$GO" "bun --eval='require(\"./lib/c.js\")' lib/b.mjs"
put "$CK/lib/c.js" "$READ"
closure_refuses "C-1417 bun attached --eval= code is scanned" "$CK/lib/c.js:1"
gates
put "$GO" "node --eval='1+1' lib/ok.mjs
node -e 'console.log(1)' notes
node --eval 'console.log(2)'"
put "$CK/lib/ok.mjs" 'console.log(1);'
lint
want "C-1417 clean eval spellings and a data argument pass (CONTROL)" 0
gates
put "$GO" 'node --eval="$X" lib/ok.mjs'
put "$CK/lib/ok.mjs" 'console.log(1);'
lint
if [ "$RC" -eq 1 ] && has "TELEMETRY-GATE-UNCLASSIFIED $GO:1"; then pass "C-1417 a dynamic attached --eval= is unclassified"; else fail "C-1417 dynamic --eval= -> rc=$RC: $OUT"; fi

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
printf '#!/usr/bin/env bash\nexit 0\n' > "$FX/$TICK_PATH"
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
if fx_select lg9-tick fx_tick && [ "$RC" -eq 0 ] && fx_listed "$TICK_PATH" && ! has "$SUITE_PATH"; then pass "LG9 a himmel-state literal selects the tick suite and not this one"; else fail "LG9 tick literal -> rc=$RC: $OUT"; fi
if fx_select lg9-other fx_other && [ "$RC" -eq 0 ] && ! has "$SUITE_PATH" && ! has "$TICK_PATH"; then pass "LG9 an unrelated change does not select it in the fixture"; else fail "LG9 unrelated fixture change -> rc=$RC: $OUT"; fi

echo
echo "state-db-writes suite: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
