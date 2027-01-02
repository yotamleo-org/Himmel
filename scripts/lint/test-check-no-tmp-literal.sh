#!/usr/bin/env bash
# Platform guard (posix-bash): POSIX bash 3.2+.

# shellcheck disable=SC2016
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
GATE="$SELF_DIR/check-no-tmp-literal.sh"

PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1"; }

if [ ! -f "$GATE" ]; then
    echo "FAIL: $GATE does not exist yet (RED)"
    exit 1
fi

TMPBASE="${TMPDIR:-$HOME/himmel_tmp}"
TMPBASE="${TMPBASE%/}"
mkdir -p "$TMPBASE" || { echo "cannot make $TMPBASE" >&2; exit 1; }
T="$(mktemp -d "$TMPBASE/no-tmp-literal.XXXXXX")" || { echo "mktemp failed" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT

N=0
mkrepo() {
    N=$((N + 1)); R="$T/r$N"
    mkdir -p "$R/scripts/lib" "$R/docs"
    git -C "$R" init -q -b main
    git -C "$R" config user.email t@example.invalid
    git -C "$R" config user.name t
    printf 'first\nold = /tmp/old\nlast\n' > "$R/scripts/old.sh"
    printf 'plain\n' > "$R/scripts/x.test.mjs"
    git -C "$R" add -A
    git -C "$R" commit -q -m base
}
commit() { git -C "$R" add -A; git -C "$R" commit -q -m change; }
gate() { OUT="$(cd "$R" && bash "$GATE" "$@" 2>&1)"; RC=$?; }
has() { case "$OUT" in *"$1"*) return 0 ;; *) return 1 ;; esac; }
want() {
    if [ "$RC" -eq "$2" ]; then pass "$1"; else fail "$1 -> rc=$RC, wanted $2: $OUT"; fi
}
check() { commit; gate --range HEAD~1; }

echo "== 1. a join('/tmp', ...) mkdtempSync fails, the tmpdir() form passes =="
mkrepo
printf "const d = mkdtempSync(join('/tmp', 'x-'));\n" >> "$R/scripts/x.test.mjs"
check
if [ "$RC" -eq 1 ] && has "scripts/x.test.mjs:2: literal tmp path: const d = mkdtempSync(join('/tmp', 'x-'));"; then pass "literal /tmp refused with path:line"; else fail "literal /tmp -> rc=$RC: $OUT"; fi
mkrepo
printf "const d = mkdtempSync(join(tmpdir(), 'x-'));\n" >> "$R/scripts/x.test.mjs"
check; want "tmpdir() form passes" 0

echo "== 2. an allow-listed file passes, an unlisted one with the same line fails =="
mkrepo
printf 'root=/tmp/guard\n' > "$R/scripts/lib/himmel-tmp.sh"
check; want "allow-listed file passes" 0
mkrepo
printf 'root=/tmp/guard\n' > "$R/scripts/lib/other.sh"
check; want "unlisted file fails" 1
mkrepo
printf 'qr-leak /tmp/x\n' > "$R/scripts/test-quiet-run.sh"
check; want "a line matching a line-pattern row passes" 0
mkrepo
printf 'echo "refusing rather than using /tmp" >&2\nd=/tmp/new-scratch\n' > "$R/scripts/quiet-run.sh"
check
if [ "$RC" -eq 1 ] && has "scripts/quiet-run.sh:2: literal tmp path: d=/tmp/new-scratch" && ! has "scripts/quiet-run.sh:1:"; then pass "a new /tmp line in a line-pattern file still fails, the allowed line does not"; else fail "line-pattern file -> rc=$RC: $OUT"; fi

mkrepo
printf '^scripts/x\\.sh$\tcd /tmp\treason\n' > "$R/scripts/lint-allow.tsv"
mkdir -p "$R/scripts/lint"; mv "$R/scripts/lint-allow.tsv" "$R/scripts/lint/no-tmp-literal-allow.tsv"
check; want "an edit to the allow list itself passes" 0
mkrepo
git -C "$R" config diff.noprefix true || fail "cannot set diff.noprefix in the fixture"
printf 'qr-leak /tmp/x\n' > "$R/scripts/test-quiet-run.sh"
printf 'd=/tmp/x\n' > "$R/scripts/other.sh"
check
if [ "$RC" -eq 1 ] && has "scripts/other.sh:1: literal tmp path: d=/tmp/x" && ! has "scripts/test-quiet-run.sh"; then pass "a diff.noprefix setting keeps the path match: the listed line passes, the unlisted one is named"; else fail "diff.noprefix -> rc=$RC: $OUT"; fi

echo "== 3. the three paths and the fallback form are refused =="
mkrepo; printf 'd=/var/tmp/x\n' >> "$R/scripts/old.sh"; check; want "/var/tmp refused" 1
mkrepo; printf 'd=/dev/shm/x\n' >> "$R/scripts/old.sh"; check; want "/dev/shm refused" 1
mkrepo; printf 'd=${TMPDIR:-/tmp}\n' >> "$R/scripts/old.sh"; check; want "a /tmp fallback refused" 1
mkrepo; printf 'cd /tmp\n' >> "$R/scripts/old.sh"; check; want "a bare /tmp at the end of the line refused" 1
mkrepo; printf '"/tmp"\n' >> "$R/scripts/old.sh"; check; want "a quoted /tmp refused" 1
mkrepo; printf 'd=//tmp/x\n' >> "$R/scripts/old.sh"; check; want "a doubled slash before tmp refused" 1
mkrepo; printf 'd=/var//tmp/x\n' >> "$R/scripts/old.sh"; check; want "a doubled slash inside /var/tmp refused" 1
mkrepo; printf 'PATH=/usr/bin://tmp/bin\n' >> "$R/scripts/old.sh"; check; want "a doubled slash after a path-list colon refused" 1
mkrepo; printf 'PATH=/opt/git://tmp/bin\n' >> "$R/scripts/old.sh"; check; want "a scheme-like name inside a path list refused" 1
mkrepo; printf 'PATH=bin://tmp/bin\n' >> "$R/scripts/old.sh"; check; want "an unknown scheme-like name before a doubled slash refused" 1
mkrepo; printf 'u=file:///tmp/cache\n' >> "$R/scripts/old.sh"; check; want "a file URL into /tmp refused" 1
mkrepo; printf 'PATH=git://tmp/bin\n' >> "$R/scripts/old.sh"; check; want "a doubled slash after any scheme-like name refused" 1
mkrepo; printf 'u=https://dev/shm/x\n' >> "$R/scripts/old.sh"; check; want "a URL whose host is named dev is refused too: an allow row is its route" 1

echo "== 4. only added lines are judged =="
mkrepo; printf 'another plain line\n' >> "$R/scripts/old.sh"; check; want "a line next to an old /tmp line passes" 0
mkrepo; printf 'first\nlast\n' > "$R/scripts/old.sh"; check; want "removing a /tmp line passes" 0
mkrepo; git -C "$R" mv scripts/old.sh scripts/new.sh; check; want "renaming a file that holds an old /tmp line passes" 0
mkrepo
printf 'a\nb\nc\nd\ne\nf\ng\nh\ni\nj\nk\nl\nm\nn\no\np\n' > "$R/scripts/long.sh"
git -C "$R" add -A; git -C "$R" commit -q -m long
printf 'x=/tmp/one\n' >> "$R/scripts/long.sh"
sed 's|^c$|c=/tmp/two|' "$R/scripts/long.sh" > "$R/scripts/long.new" && mv "$R/scripts/long.new" "$R/scripts/long.sh"
check
if [ "$RC" -eq 1 ] && has "scripts/long.sh:3:" && has "scripts/long.sh:17:"; then pass "both hunks report their own line numbers"; else fail "two hunks -> rc=$RC: $OUT"; fi

echo "== 5. strings that are not a standalone tmp path pass =="
mkrepo
{
    printf 'a=$HOME/tmp/x\n'
    printf 'b=./tmp/x\n'
    printf 'c=/tmpfile\n'
    printf 'd=/private/tmp/x\n'
    printf 'e=/tmp-reap\n'
    printf 'f="$root"/x/tmp/y\n'
    printf 'g=${d}/tmp\n'
} >> "$R/scripts/old.sh"
check; want "near misses pass" 0

echo "== 6. only scripts/ files other than markdown are judged =="
mkrepo; printf 'see /tmp/x\n' > "$R/docs/a.sh"; check; want "a file outside scripts passes" 0
mkrepo; printf 'never use /tmp/x\n' > "$R/scripts/README.md"; check; want "a markdown file passes" 0

echo "== 6b. a line that only names the folder passes, one that could write there is refused =="
only_names() { mkrepo; printf '%s\n' "$2" > "$R/scripts/$1"; check; want "names only, $1: $2" 0; }
could_write() { mkrepo; printf '%s\n' "$2" > "$R/scripts/$1"; check; want "could write, $1: $2" 1; }
only_names new.sh '# scratch never goes to /tmp'
only_names new.mjs '// scratch never goes to /tmp'
only_names new.sh '    /tmp|/tmp/*|/var/tmp/*) return 0 ;;'
only_names new.mjs ' * scratch never goes to /tmp'
only_names new.sh 'echo "refusing rather than using /tmp" >&2'
only_names test-new.sh 'run_hook deny "14: git config core.hooksPath /tmp/x"'
only_names new.test.ts "  'the note in /tmp/h.md stays',"
could_write new.sh 'd=/tmp/x # never /tmp'
could_write new.sh '    /tmp/*) out=/tmp/x ;;'
could_write new.sh '    *) out=/tmp/x ;;'
could_write new.sh '    *) mkdir -p /tmp/x ;;'
could_write new.sh '  */sh) echo a > /tmp/out ;;'
could_write new.mjs "/* a note */ writeFileSync('/tmp/x', text);"
could_write new.sh 'echo "go now" && git clone "$u" "/tmp/x"'
could_write new.sh 'log "starting up"; curl -o "/tmp/x" "$u"'
could_write new.sh 'echo "a b" && run --out "/tmp/x"'
could_write test-new.sh 'git worktree add "/tmp/wt" main'
could_write test-new.sh 'curl -o "/tmp/x" "$u"'
could_write test-new.sh 'git clone "$u" "/tmp/x"'
could_write test-new.sh 'rsync -a src/ "/tmp/x/"'
could_write test-new.sh 'bash tool.sh --out "/tmp/x"'
could_write test-new.sh 'rm -rf "/tmp/x"'
could_write test-new.sh 'T="${TMPDIR-/tmp}/x"'
could_write test-new.sh 'mkfifo "/tmp/x.pipe"'
could_write test-new.sh 'git -C "/tmp/repo" commit -q -m x'
could_write test-new.py "os.makedirs('/tmp/x', exist_ok=True)"
could_write test-new.py "subprocess.run('git init /tmp/x', shell=True)"
could_write new.test.ts "fs.createWriteStream('/tmp/x.log');"
could_write new.test.ts "  cwd: '/tmp',"
could_write new.sh 'echo "a line" > /tmp/out'
could_write new.sh 'echo "a line" | tee "/tmp/out"'
could_write new.sh 'echo "$(run "/tmp/x y")"'
could_write new.sh 'printf "%s\n" "/tmp/scratch"'
could_write new.sh 'run --out "/tmp/x"'
could_write test-new.sh 'T="$(mktemp -d "${TMPDIR:-/tmp}/x.XXXXXX")"'
could_write test-new.sh 'run "a word" > /tmp/out'
could_write test-new.sh 'rm -rf /tmp/x'
could_write new.test.ts "const d = mkdtempSync('/tmp/x-');"
could_write new.test.ts "  env: { TMPDIR: '/tmp' },"
could_write new.test.ts "writeFileSync('/tmp/x', text);"

echo "== 7. --tip and bad input =="
mkrepo
printf 'd=/tmp/x\n' >> "$R/scripts/old.sh"; commit
printf 'plain too\n' >> "$R/scripts/old.sh"; commit
gate --range HEAD~2 --tip HEAD~1; want "--tip judges the named tip" 1
gate --range HEAD~1; want "the range excludes the earlier commit" 0
gate --range no-such-ref; want "an unknown base is rc 2" 2
gate --range HEAD~1 --tip no-such-ref; want "an unknown tip is rc 2" 2
gate; want "no arguments is rc 2" 2
mkdir -p "$T/bare"; cp "$GATE" "$T/bare/"
OUT="$(cd "$R" && bash "$T/bare/check-no-tmp-literal.sh" --range HEAD~1 2>&1)"; RC=$?
want "a missing allow list is rc 2, not a pass" 2
mkdir -p "$T/dirlist/no-tmp-literal-allow.tsv/sub"
cp "$GATE" "$T/dirlist/"
OUT="$(cd "$R" && bash "$T/dirlist/check-no-tmp-literal.sh" --range HEAD~1 2>&1)"; RC=$?
probe="$(awk 'BEGIN { print (getline x < "/") }' 2>/dev/null)"; probe_rc=$?
if [ "$probe_rc" -ne 0 ]; then
    if [ "$RC" -eq 2 ] && has "awk failed (rc=$probe_rc)"; then pass "an awk that aborts on a directory read fails the gate closed, rc 2"; else fail "awk aborts on a directory (rc=$probe_rc) -> gate rc=$RC: $OUT"; fi
elif [ "$probe" = "-1" ]; then
    if [ "$RC" -eq 2 ] && has "allow list $T/dirlist/no-tmp-literal-allow.tsv cannot be read"; then pass "an allow list awk cannot read fails closed with its name"; else fail "awk read error -> rc=$RC: $OUT"; fi
else
    pass "(this awk reads a directory as empty: the awk read-error row is skipped)"
fi
if [ "$(id -u)" -ne 0 ]; then
    mkdir -p "$T/unreadable"
    if ! cp "$GATE" "$SELF_DIR/no-tmp-literal-allow.tsv" "$T/unreadable/"; then fail "cannot set up the unreadable-list fixture"; fi
    chmod 000 "$T/unreadable/no-tmp-literal-allow.tsv"
    OUT="$(cd "$R" && bash "$T/unreadable/check-no-tmp-literal.sh" --range HEAD~1 2>&1)"; RC=$?
    chmod 600 "$T/unreadable/no-tmp-literal-allow.tsv"
    if [ "$RC" -eq 2 ] && has "allow list $T/unreadable/no-tmp-literal-allow.tsv cannot be read"; then pass "an unreadable allow list is rc 2 and names the file"; else fail "unreadable allow list -> rc=$RC: $OUT"; fi
fi

echo "== 8. a base that moved on does not turn its own fixes into this branch's additions =="
mkrepo
git -C "$R" checkout -q -b br
printf 'plain too\n' >> "$R/scripts/x.test.mjs"; commit
git -C "$R" checkout -q main
printf 'first\nlast\n' > "$R/scripts/old.sh"; commit
git -C "$R" checkout -q br
gate --range main; want "a branch behind a main that removed an old /tmp line passes" 0
mkrepo
git -C "$R" checkout -q -b br
printf 'd=/tmp/x\n' >> "$R/scripts/x.test.mjs"; commit
git -C "$R" checkout -q main
printf 'later\n' >> "$R/scripts/old.sh"; commit
git -C "$R" checkout -q br
gate --range main; want "a branch behind main still fails on its own /tmp line" 1
printf 'plain\n' > "$R/scripts/x.test.mjs"; commit
gate --range main; want "the net diff is judged: a later commit that repairs the line passes" 0
gate --range main --tip HEAD~1; want "--tip at the repaired-away commit still fails (a different tip, a different verdict)" 1

echo "== 9. the pre-push hook runs this gate against origin/main, so a /tmp path fails before the push =="
CFG="$SELF_DIR/../../scripts/hooks/fixtures/former-commit-checks.yaml"
ENTRY="$(awk '/- id: no-tmp-literal$/ { on = 1 } on && /entry: / { sub(/.*entry: /, ""); print; exit }' "$CFG")"
case "$ENTRY" in
    "bash -c 'bash scripts/lint/check-no-tmp-literal.sh --range origin/main --tip \"\${PRE_COMMIT_TO_REF:-HEAD}\"'") pass "no-tmp-literal hook registered with the origin/main range" ;;
    *) fail "no-tmp-literal hook entry missing or changed in .pre-commit-config.yaml: '$ENTRY'" ;;
esac
if awk '/- id: no-tmp-literal$/ { on = 1; next } on && /- id: / { exit } on && /stages: \[pre-push\]/ { f = 1; exit } END { exit !f }' "$CFG"; then pass "no-tmp-literal hook runs at pre-push"; else fail "no-tmp-literal hook is not at stage pre-push"; fi
mkrepo
mkdir -p "$R/scripts/lint"; cp "$GATE" "$SELF_DIR/no-tmp-literal-allow.tsv" "$R/scripts/lint/"
git -C "$R" add -A; git -C "$R" commit -q -m gate
git -C "$R" update-ref refs/remotes/origin/main HEAD
printf 'd=/tmp/x\n' > "$R/scripts/new.sh"; commit
OUT="$(cd "$R" && bash -c "$ENTRY" 2>&1)"; RC=$?; want "the hook entry refuses a /tmp literal before the push" 1
printf 'd="$TMPDIR/x"\n' > "$R/scripts/new.sh"; commit
OUT="$(cd "$R" && bash -c "$ENTRY" 2>&1)"; RC=$?; want "the hook entry passes once the line is repaired" 0
git -C "$R" checkout -q -b other
printf 'd=/tmp/y\n' > "$R/scripts/other.sh"; commit
git -C "$R" checkout -q -
OUT="$(cd "$R" && PRE_COMMIT_TO_REF=other bash -c "$ENTRY" 2>&1)"; RC=$?; want "a push of another ref judges that ref, not the checked-out HEAD" 1

echo "== 10. a tip with no shared history is scanned in full, not skipped =="
orphan() {
    git -C "$R" checkout -q --orphan "$1" || fail "cannot make the orphan $1"
    git -C "$R" rm -rq -f . || fail "cannot empty the orphan $1"
    mkdir -p "$R/data"; printf '{}\n' > "$R/data/graph.json"
}
orphan_commit() { git -C "$R" add -A; git -C "$R" commit -q -m orphan; git -C "$R" checkout -q main; }
mkrepo
orphan graph-data; orphan_commit
gate --range main --tip graph-data
if [ "$RC" -eq 0 ] && has "shares no history with the base, scanned in full"; then pass "an orphan tip with no scripts/ passes and says it was scanned in full"; else fail "orphan tip without scripts -> rc=$RC: $OUT"; fi
mkrepo
orphan graph-data; mkdir -p "$R/scripts"; printf 'd="$TMPDIR/x"\n' > "$R/scripts/clean.sh"; orphan_commit
gate --range main --tip graph-data; want "an orphan tip with a clean scripts/ file passes" 0
mkrepo
orphan graph-data; mkdir -p "$R/scripts"; printf 'd=/tmp/x\n' > "$R/scripts/bad.sh"; orphan_commit
gate --range main --tip graph-data
if [ "$RC" -eq 1 ] && has "scripts/bad.sh:1: literal tmp path: d=/tmp/x"; then pass "an orphan tip that adds a /tmp literal under scripts/ is refused (no bypass)"; else fail "orphan tip with a literal -> rc=$RC: $OUT"; fi
mkrepo
orphan graph-data; mkdir -p "$R/scripts/lib"; printf 'root=/tmp/guard\n' > "$R/scripts/lib/himmel-tmp.sh"; orphan_commit
gate --range main --tip graph-data; want "an orphan tip keeps the allow list: an allow-listed file passes" 0

echo
echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
