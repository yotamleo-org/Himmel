#!/usr/bin/env bash
# evidence: uninstall stops the qmd MCP server the install started from the himmel fork path, and leaves an unrelated qmd-shaped process running.
# not-shown: the real bun server and the real install, macOS (the Tart proof is in the PR body) and the systemd boot unit, which uninstall does not touch
# shellcheck disable=SC2329
set -u
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

w="$(mktemp -d "${TMPDIR:?}/ev-12603.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
w="$(cd "$w" && pwd -P)" || fail "no scratch directory"
pids=""
cleanup() {
    for p in $pids; do kill "$p" 2>/dev/null; done
    rm -rf -- "$w"
}
trap cleanup EXIT

root="$PWD"
fh="$w/fh"
fork="$fh/qmd-fork"
mkdir -p "$fh/prov" "$fh/.claude" "$fh/cwd" "$fork/dist/cli" "$w/bin" "$w/other"
printf '{}\n' > "$fh/.claude/settings.json"
printf "ok\n" > "$fork/build-ok"

printf '#!/usr/bin/env bash\nwhile :; do sleep 1; done\n' > "$w/standin.sh"
start() {
    bash "$w/standin.sh" "$@" >/dev/null 2>&1 &
    pids="$pids $!"
    echo $!
}
state() { kill -0 "$1" 2>/dev/null && echo running || echo stopped; }

export HOME="$fh"
export HIMMEL_PROVENANCE_DIR="$fh/prov"
unset CLAUDE_CONFIG_DIR;
export GIT_CONFIG_NOSYSTEM="1"
export QMD_FORK_DIR="$fork"
export BUN_INSTALL="$w/no-bun"
export PATH="$w/bin:$PATH"
printf '#!/usr/bin/env bash\nexit 0\n' > "$w/bin/qmd"
chmod 755 "$w/bin/qmd"

# shellcheck source=/dev/null
. scripts/lib/provenance.sh
# shellcheck source=/dev/null
. scripts/lib/provenance-identity.sh
( prov_begin --writer install.sh -- seed-12603 >/dev/null
  prov_record create file "$fork/build-ok" --pre-absent --post-file "$fork/build-ok" \
      --scope machine --class code --row qmd-fork --writer qmd-bin.sh --field preexisted=false >/dev/null
  prov_end ok >/dev/null ) || fail "could not seed the install ledger"

echo "1. the install's qmd server is running, beside an unrelated qmd-shaped process"
server="$(start "$fork/dist/cli/qmd.js" mcp --http --port 8181)"
decoy="$(start "$w/other/qmd.js" mcp --http --port 8181)"
sleep 1
echo "   himmel fork server (pid <pid>): $(state "$server")"
echo "   unrelated qmd.js server elsewhere (pid <pid>): $(state "$decoy")"

echo "2. uninstall --yes"
( cd "$fh/cwd" && bash "$root/scripts/uninstall.sh" --yes --skip-tasks --skip-plugins --skip-hooks >"$w/out.txt" 2>&1 )
rc=$?
echo "   exit status: $rc"
grep -a 'qmd server' "$w/out.txt" | sed 's/pid [0-9]*/pid <pid>/; s#'"$w"'#<sandbox>#g' | sed 's/^/   /'

echo "3. after uninstall"
after_server="$(state "$server")"
after_decoy="$(state "$decoy")"
echo "   himmel fork server: $after_server"
echo "   unrelated qmd.js server: $after_decoy"

bad=""
[ "$after_server" = stopped ] || bad="$bad install-server-still-running"
[ "$after_decoy" = running ] || bad="$bad unrelated-process-killed"
[ "$rc" -eq 0 ] || bad="$bad uninstall-exit-$rc"
if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
