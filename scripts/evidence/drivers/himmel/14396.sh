#!/usr/bin/env bash
# evidence: lines.mjs, run by Node (https://nodejs.org/api/), reports a move of a line of work as saved when the order cannot be read back right after it, so nobody runs the move a second time
# not-shown: a read that works, which the state suites cover, and the refusal of a state on a row that is not a line, which was there before this change
# verify: fix
# mutate: scripts/state/lines.mjs::The change is saved, but the order could not be read.
set -u
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/state/lines.mjs ] || fail "no order of work lines at this ref"
command -v node >/dev/null 2>&1 || fail "no node"
w="$(mktemp -d "${TMPDIR:?}/ev-14396.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)" || fail "no scratch directory"
mkdir "$w/home" || fail "no scratch directory"
export HOME="$w/home" HIMMEL_TMP_ROOT="$w" HIMMEL_STATE_DB_DIR="$w/state"
node scripts/state/himmel-state.mjs enable >/dev/null || fail "no state database"
printf 'if (process.argv[3] === "list") { console.error("read refused"); process.exit(7); }\n' > "$w/refuse.mjs"

rc=0
said="$(NODE_OPTIONS="--import=$w/refuse.mjs" node scripts/state/lines.mjs shift --front first --by chief --why asked --owner mcp:lead 2>&1)" || rc=$?
printf 'move ended %s\n%s\n' "$rc" "$said"
log="$(node scripts/state/lines.mjs log)" || fail "the log cannot be read"
[[ "$log" == *"new -> front 1"* ]] || fail "the line was not written"
[ "$rc" = 0 ] || fail "a saved move ended as a failure"
[[ "$said" == *"The change is saved"* ]] || fail "the move does not say it is saved"
echo "EVIDENCE-CLAIM holds"
