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
sed 's/afterEach(() => reset());/afterEach(() => rmSync(root, { recursive: true }));/' "$W/blocks.test.ts" >"$W/group.test.ts"
row "cleanup in the same group covers the shared root" 0 "$W/group.test.ts"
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
