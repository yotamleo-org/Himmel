#!/usr/bin/env bash
# Promise: a test that makes a temp dir and never removes it fails this check.
# Platform guard (posix-bash): POSIX bash 3.2+.

set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)" || exit 2
lint="$here/check-test-tmp-cleanup.sh"
repo="$(cd "$here/../.." && pwd)" || exit 2

. "$repo/scripts/lib/prim.sh" || exit 2
W="$(tmpdir)" || exit 2
trap 'rm -rf "$W"' EXIT

fails=0
row() {
    local name="$1" want="$2" rc; shift 2
    bash "$lint" "$@" >"$W/out" 2>&1; rc=$?
    if [ "$rc" = "$want" ]; then echo "ok - $name"; else echo "FAIL - $name (rc $rc, want $want)"; cat "$W/out"; fails=$((fails + 1)); fi
}

# shellcheck disable=SC2016
{
    printf '%s\n' "root = mkdtempSync(join(tmpdir(), 'x-'));" "rmSync(other, { recursive: true });" >"$W/leak.test.ts"
    printf '%s\n' "root = mkdtempSync(join(tmpdir(), 'x-'));" "afterEach(() => rmSync(root, { recursive: true }));" >"$W/clean.test.ts"
    printf '%s\n' "const f = join(mkdtempSync(join(tmpdir(), 'x-')), 'a');" "rmSync(f, {});" >"$W/inline.test.ts"
}

row "a TS temp root with no rmSync fails" 1 "$W/leak.test.ts"
row "a TS temp root removed by rmSync passes" 0 "$W/clean.test.ts"
row "an unassigned TS temp dir fails" 1 "$W/inline.test.ts"
row "a leak beside a clean file still fails" 1 "$W/clean.test.ts" "$W/leak.test.ts"
printf '%s\n' "root = mkdtempSync(" "  join(tmpdir(), 'x-'));" >"$W/split.test.ts"
row "a split TS temp root with no cleanup fails" 1 "$W/split.test.ts"
printf '%s\n' "beforeEach(() => { root = mkdtempSync(join(tmpdir(), 'x-')); });" "it('one', () => { rmSync(root, {}); });" "it('two', () => {});" >"$W/once.test.ts"
row "one test cannot clean up a shared fixture for its siblings" 1 "$W/once.test.ts"
cat >"$W/test-shell.sh" <<'EOF'
root="$(mktemp -d "$TMPDIR/root.XXXXXX")"
trap 'rm -rf "$other"' EXIT
EOF
row "a shell root without a matching exit trap fails" 1 "$W/test-shell.sh"
sed 's/other/root/' "$W/test-shell.sh" >"$W/test-clean.sh"
row "a shell root with its own exit trap passes" 0 "$W/test-clean.sh"
for prefix in "env" "command" "TMPDIR=." "env TMPDIR=." "env -i" "env -u TMPDIR" "env -iu TMPDIR" "command -p" "command -p --" "TMPDIR=\"\$(pwd)\""; do
    sed "s/mktemp/$prefix mktemp/" "$W/test-shell.sh" >"$W/test-prefix.sh"
    row "$prefix mktemp needs cleanup" 1 "$W/test-prefix.sh"
    sed "s/mktemp/$prefix mktemp/" "$W/test-clean.sh" >"$W/test-prefix.sh"
    row "$prefix mktemp with cleanup passes" 0 "$W/test-prefix.sh"
done
cat >"$W/test-early.sh" <<'EOF'
trap "rm -rf \"$root\"" EXIT
root="$(mktemp -d "$TMPDIR/root.XXXXXX")"
EOF
row "the directory was unset when the trap expanded it" 1 "$W/test-early.sh"
{ tail -n 1 "$W/test-early.sh"; head -n 1 "$W/test-early.sh"; } >"$W/test-late.sh"
row "expansion after allocation removes the directory" 0 "$W/test-late.sh"
cat >"$W/test-deferred.sh" <<'EOF'
trap "rm -rf \"\$root\"" EXIT
root="$(mktemp -d "$TMPDIR/root.XXXXXX")"
EOF
row "an escaped variable expands on exit" 0 "$W/test-deferred.sh"
cat >"$W/test-literal-root.sh" <<'EOF'
root="$(mktemp -d "$TMPDIR/root.XXXXXX")"
trap "rm -rf '\$root'" EXIT
EOF
row "single quotes on exit leave the escaped variable literal" 1 "$W/test-literal-root.sh"
cat >"$W/test-expanded-root.sh" <<'EOF'
root="$(mktemp -d "$TMPDIR/root.XXXXXX")"
trap "rm -rf '$root'" EXIT
EOF
row "an already expanded root inside single quotes is removed" 0 "$W/test-expanded-root.sh"
cat >"$W/test-read.sh" <<'EOF'
content="$(<"$file")"
root="$(mktemp -d "$TMPDIR/root.XXXXXX")"
trap 'echo "a;b"; rm -rf "$root"' EXIT
EOF
row "a redirect-only read and quoted separator leave cleanup intact" 0 "$W/test-read.sh"
cat >"$W/test-read-doc.sh" <<'EOF'
content="$(cat <<TEXT
$(mktemp -d "$TMPDIR/root.XXXXXX")
TEXT
)"
EOF
row "expansions inside a redirected substitution are checked" 1 "$W/test-read-doc.sh"
cat >"$W/test-ticks.sh" <<'EOF'
root=`mktemp -d "$TMPDIR/root.XXXXXX"`
EOF
row "backtick allocation without cleanup fails" 1 "$W/test-ticks.sh"
tail -n 1 "$W/test-clean.sh" >>"$W/test-ticks.sh"
row "backtick allocation with cleanup passes" 0 "$W/test-ticks.sh"
echo "mktemp -d root.XXXXXX" >"$W/test-bare.sh"
row "a bare directory allocation leaks" 1 "$W/test-bare.sh"
cat >"$W/example" <<'EOF'
cat <<'EXAMPLE'
trap 'rm -rf "$root"' EXIT
EXAMPLE
EOF
cat "$W/test-shell.sh" "$W/example" >"$W/test-doc.sh"
row "a trap in a heredoc cannot clean up the script" 1 "$W/test-doc.sh"
cat "$W/test-clean.sh" >"$W/test-doc.sh"
cat >>"$W/test-doc.sh" <<'EOF'
cat <<EXAMPLE
trap - EXIT
mktemp -d example.XXXXXX
EXAMPLE
EOF
row "a heredoc cannot clear a trap or run a bare command" 0 "$W/test-doc.sh"
cat >"$W/test-expansion.sh" <<'EOF'
cat <<EXAMPLE
$(mktemp -d "$TMPDIR/root.XXXXXX")
EXAMPLE
EOF
row "an unquoted heredoc expands command substitutions" 1 "$W/test-expansion.sh"
sed "s/<<EXAMPLE/<<'EXAMPLE'/" "$W/test-expansion.sh" >"$W/test-literal.sh"
row "a quoted heredoc keeps command substitutions literal" 0 "$W/test-literal.sh"
cat >"$W/test-text.sh" <<'EOF'
x=$(( 1 << 2 ))
grep -q "<<'EOF' " file
mktemp -d root.XXXXXX
EOF
row "shifts and quoted text cannot hide a bare allocation" 1 "$W/test-text.sh"
{ head -n 1 "$W/test-text.sh"; cat "$W/test-clean.sh"; } >"$W/test-shift.sh"
row "a shift does not hide a cleanup trap" 0 "$W/test-shift.sh"
cat >"$W/test-redir.sh" <<'EOF'
root="$(mktemp -d "$TMPDIR/root.XXXXXX")"
cat <<'MY-EOF'>out
trap 'rm -rf "$root"' EXIT
MY-EOF
EOF
row "a redirected heredoc with a hyphenated delimiter cannot supply cleanup" 1 "$W/test-redir.sh"
sed '2s/^/# /' "$W/test-expansion.sh" >"$W/test-hash.sh"
row "a hash in a heredoc does not suppress expansion" 1 "$W/test-hash.sh"
echo "if true; then mktemp -d root.XXXXXX; fi" >"$W/test-then.sh"
row "a bare allocation inside a branch still leaks" 1 "$W/test-then.sh"
for reset in "false || trap - EXIT" "if true; then trap - EXIT; fi" "for i in 1; do trap - EXIT; done" "false || { trap - EXIT; return 1; }" "command -p -- trap - EXIT"; do
    { cat "$W/test-clean.sh"; echo "$reset"; } >"$W/test-inline.sh"
    row "inline reset clears cleanup in $reset" 1 "$W/test-inline.sh"
done
cat >"$W/test-args.sh" <<'EOF'
a="$(mktemp -d "$TMPDIR/first.XXXXXX")"; b="$(mktemp -d "$TMPDIR/other.XXXXXX")"
trap 'rm -rf "$a" "$b"' EXIT
EOF
row "both roots are removed" 0 "$W/test-args.sh"
sed 's/-rf/-f/' "$W/test-args.sh" >"$W/test-file.sh"
row "removing only files leaves the roots" 1 "$W/test-file.sh"
sed 's|b"|b/sub"|' "$W/test-args.sh" >"$W/test-sub.sh"
row "removing a child leaves the root" 1 "$W/test-sub.sh"
echo "trap - EXIT" >>"$W/test-args.sh"
row "a cleared trap no longer removes the roots" 1 "$W/test-args.sh"
cat >"$W/blocks.test.ts" <<'EOF'
describe("left", () => {
  beforeEach(() => {
    mkdirSync(p, { recursive: true });
    root = mkdtempSync( // shared
      join(tmpdir(), "x-"));
  });
  afterEach(() => reset());
  it("one", () => { rmSync(root, { recursive: true }); });
  it("two", () => {});
});
describe("right", () => {
  afterEach(() => rmSync(root, { recursive: true }));
});
EOF
row "cleanup in a sibling group cannot cover the shared root" 1 "$W/blocks.test.ts"
for modifier in skip only 'each([[1]])' 'each<[number]>([[1]])' "each\`a\`" 'each<Record<string, string>>([{}])' 'each<{ fn: () => void }>(rows)' "only.each<T>\`a\`" 'skip.each<T>(rows)'; do
    sed "s/^describe(\"right\"/describe.$modifier(\"right\"/" "$W/blocks.test.ts" >"$W/sibling.test.ts"
    row "a describe.$modifier sibling cannot cover the shared root" 1 "$W/sibling.test.ts"
done
awk '/^describe\("right"/ { print "describe.each\140a"; print "1"; sub(/^describe/, "\140") } 1' "$W/blocks.test.ts" >"$W/multiline.test.ts"
row "a multiline parameterized sibling cannot cover the shared root" 1 "$W/multiline.test.ts"
{ echo "const x = 1; // describe.each\`"; cat "$W/leak.test.ts"; } >"$W/comment.test.ts"
row "a tag inside a comment cannot hide the next allocation" 1 "$W/comment.test.ts"
cat >"$W/template.test.ts" <<'EOF'
beforeEach(() => { root = mkdtempSync(join(tmpdir(), "x-")); });
afterEach(() => { fetch(`http://127.0.0.1:${port}`); });
it("one", () => { rmSync(root, { recursive: true }); });
it("two", () => {});
EOF
row "a URL in a template cannot extend teardown into the next test" 1 "$W/template.test.ts"
cat >"$W/apostrophe.test.ts" <<'EOF'
const s = `don't`; root = mkdtempSync(join(tmpdir(), 'x-'));
EOF
row "an apostrophe inside a template cannot hide an allocation" 1 "$W/apostrophe.test.ts"
cat >"$W/tagged-url.test.ts" <<'EOF'
describe.each`url | http://example.test`("urls", () => {
  beforeEach(() => { root = mkdtempSync(join(tmpdir(), "x-")); });
});
EOF
row "a URL in a tagged template cannot hide later allocations" 1 "$W/tagged-url.test.ts"
cp "$W/tagged-url.test.ts" "$W/tagged-clean.test.ts"
echo 'afterEach(() => rmSync(root, { recursive: true }));' >>"$W/tagged-clean.test.ts"
row "the outer group can clean a tagged fixture" 0 "$W/tagged-clean.test.ts"
sed 's/afterEach(() => reset());/afterEach(() => rmSync(root, { recursive: true }));/' "$W/blocks.test.ts" >"$W/group.test.ts"
row "cleanup in the same group covers the shared root" 0 "$W/group.test.ts"
sed 's/^describe("left"/describe.each([[1]])("left"/' "$W/group.test.ts" >"$W/each.test.ts"
row "cleanup in the same parameterized group passes" 0 "$W/each.test.ts"
cat >"$W/test-suffix.sh" <<'EOF'
sub="$(mktemp -d "$TMPDIR/root.XXXXXX")/child"
trap 'rm -rf "$sub"' EXIT
EOF
row "an assigned subpath leaves the root" 1 "$W/test-suffix.sh"
cat >"$W/test-reset.sh" <<'EOF'
root="$(mktemp -d "$TMPDIR/root.XXXXXX")"; trap 'rm -rf "$root"' EXIT
EOF
row "an exit trap after an assignment removes the root" 0 "$W/test-reset.sh"
sed 's/$/; trap - exit # reset/' "$W/test-reset.sh" >"$W/test-chained.sh"
row "a trailing reset clears the exit trap" 1 "$W/test-chained.sh"
echo "trap exit INT TERM" >>"$W/test-reset.sh"
row "an interrupt trap leaves the exit trap intact" 0 "$W/test-reset.sh"
{ cat "$W/test-reset.sh"; echo "trap exit-handler INT"; } >"$W/test-handler.sh"
row "a hyphenated interrupt handler leaves the exit trap intact" 0 "$W/test-handler.sh"
echo "trap -p EXIT" >>"$W/test-handler.sh"
row "printing an exit trap does not replace it" 0 "$W/test-handler.sh"
for override in "cleanup EXIT" "exit INT EXIT" ": EXIT" "0 INT" "2 0" "./cleanup.sh EXIT" "cleanup-tmp EXIT" "\$cleanup EXIT"; do
    { cat "$W/test-reset.sh"; echo "trap $override"; } >"$W/test-override.sh"
    row "trap $override replaces the exit cleanup" 1 "$W/test-override.sh"
done
echo "trap 0" >>"$W/test-clean.sh"
row "a numeric reset clears the previous trap" 1 "$W/test-clean.sh"
cat >"$W/regex.test.ts" <<'EOF'
beforeEach(() => { root = mkdtempSync(join(tmpdir(), "x-")); });
afterEach(() => { p.split(/\//); });
it("one", () => { rmSync(root, { recursive: true }); });
it("two", () => {});
EOF
row "an escaped slash cannot extend afterEach into the next test" 1 "$W/regex.test.ts"
cat >"$W/backtick.test.ts" <<'EOF'
s.replace(/`/g, "");
root = mkdtempSync(join(tmpdir(), "x-"));
EOF
row "a backtick in a regex cannot hide the next allocation" 1 "$W/backtick.test.ts"
cat >"$W/class.test.ts" <<'EOF'
const quoted = /[/`'"]/;
root = mkdtempSync(join(tmpdir(), "x-"));
EOF
row "a slash inside a character class does not end a regex" 1 "$W/class.test.ts"
cat >"$W/quote-regex.test.ts" <<'EOF'
beforeEach(() => { root = mkdtempSync(join(tmpdir(), "x-")); });
afterEach(() => { s.replace(/'/g, ""); });
it("one", () => { rmSync(root, { recursive: true }); });
it("two", () => {});
EOF
row "a quote in a regex cannot extend teardown" 1 "$W/quote-regex.test.ts"
cat >"$W/block-comment.test.ts" <<'EOF'
beforeEach(() => { root = mkdtempSync(join(tmpdir(), "x-")); });
afterEach(() => { /* don't remove yet */ reset(); });
it("one", () => { rmSync(root, { recursive: true }); });
it("two", () => {});
EOF
row "a quote in a block comment cannot extend teardown" 1 "$W/block-comment.test.ts"
cat >"$W/hidden.test.ts" <<'EOF'
/* don't leak */ root = mkdtempSync(join(tmpdir(), "x-"));
EOF
row "a quote in a block comment cannot hide an allocation" 1 "$W/hidden.test.ts"
cat >"$W/commented.test.ts" <<'EOF'
root = mkdtempSync(join(tmpdir(), "x-"));
/* old cleanup
rmSync(root, { recursive: true });
*/
EOF
row "a commented removal does not clean up" 1 "$W/commented.test.ts"
cat >"$W/division.test.ts" <<'EOF'
root = mkdtempSync(join(tmpdir(), "x-"));
const ratio = a / b; rmSync(root, { recursive: true }); const inverse = b / a;
EOF
row "division leaves the following cleanup visible" 0 "$W/division.test.ts"
cat >"$W/parent.test.ts" <<'EOF'
afterEach(() => rmSync(wallet, { recursive: true }));
describe("nested", () => {
  beforeEach(() => { wallet = mkdtempSync(join(tmpdir(), "x-")); });
});
EOF
row "the outer group cleans a nested root" 0 "$W/parent.test.ts"
row "a missing file cannot be evaluated" 2 "$W/nope.test.ts"

cd "$repo" || exit 2
suites=()
while IFS= read -r f; do suites+=("$f"); done < <(git grep -lE "mkdtempSync\(join\(tmpdir\(\), '(release-engine|release-cli|repair-command)-" -- scripts/jira/src)
if [ "${#suites[@]}" -lt 9 ]; then
    echo "FAIL - found ${#suites[@]} release suites, want at least 9"; fails=$((fails + 1))
else
    row "the release and repair suites remove their temp dirs" 0 "${suites[@]}"
fi

[ "$fails" -eq 0 ] || { echo "$fails FAILURE(S)"; exit 1; }
echo "ALL PASS"
