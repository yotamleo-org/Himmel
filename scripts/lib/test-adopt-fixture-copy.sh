#!/usr/bin/env bash
# Promise: the adopt tests copy the repository although another test removes its own file meanwhile, and a copy that fails says why.
# Usage: bash scripts/lib/test-adopt-fixture-copy.sh
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/prim.sh
. "$here/prim.sh" || exit 1
t=$(tmpdir) || exit 1
trap 'rm -rf "$t"' EXIT
bad=0
is() { local label=$1; shift; if test "$@"; then echo "PASS $label"; else echo "FAIL $label"; bad=1; fi; }

mkdir -p "$t/repo/scripts/lib" "$t/repo/gone" "$t/bin"
cp "$here/git-clean.sh" "$here/hermetic-path.sh" "$t/repo/scripts/lib/"
echo kept >"$t/repo/scripts/adopt.sh"
echo deleted >"$t/repo/gone/before"
ln -s nowhere "$t/repo/link"
git init -q "$t/repo" && git -C "$t/repo" add -A && rm -r "$t/repo/gone"

cat >"$t/bin/python3" <<STUB
#!/usr/bin/env bash
if [ "\${1:-}" = -c ] && [ -e "$t/meanwhile" ]; then
    cat >"$t/list"
    . "$t/meanwhile"
    exec "$(command -v python3)" "\$@" <"$t/list"
fi
exec "$(command -v python3)" "\$@"
STUB
chmod +x "$t/bin/python3"
copy() {
    said=$(cd "$t/repo" && PATH="$t/bin:$PATH" bash -c 'set -uo pipefail
        . "$1" && cd "$repo_root" && printf "copied %s\n" * scripts/a*' _ "$here/adopt-test-fixture.sh" 2>&1)
    rc=$?
}

echo short-lived >"$t/repo/another-test.js"
echo "rm -f '$t/repo/another-test.js'" >"$t/meanwhile"
copy
is "a file that goes away during the copy does not stop it ($said)" "$rc" = 0
is "the other files are copied, no removed file or folder is" "$(grep '^copied' <<<"$said" | tr '\n' ' ')" = "copied link copied scripts copied scripts/adopt.sh "

echo plain >"$t/repo/another-test.js"
echo "rm '$t/repo/another-test.js'; mkfifo '$t/repo/another-test.js'" >"$t/meanwhile"
copy
is "a file that cannot be copied stops the test" "$rc" = 1
is "the failure names the file and the reason ($said)" "$(grep -c 'FAIL: .*\(another-test.js.*named pipe\)' <<<"$(tr '\n' ' ' <<<"$said")")" = 1
exit "$bad"
