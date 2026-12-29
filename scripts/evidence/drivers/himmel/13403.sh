#!/usr/bin/env bash
# evidence: The updater's plugin-update test passes without asking the package registry for a version (https://github.com/yotamleo-org/Himmel).
# verify: fix
# mutate: scripts/lib/testlib-npm-view-stub.sh::export PATH="$dir:$PATH"
# tools: bun
# not-shown: https://github.com/yotamleo-org/Himmel
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
. scripts/lib/prim.sh || fail "no prim.sh"
TMP="$(tmpdir)" || fail "no scratch dir"
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home" USERPROFILE=''
mkdir -p "$HOME" "$TMP/bin"
cat > "$TMP/bin/npm" <<EOF || fail "cannot write the npm stand-in"
#!/bin/sh
[ "\$1" = view ] && { echo asked >> "$TMP/asked"; exit 1; }
[ "\$1" = --version ] && echo 11.0.0
exit 0
EOF
: > "$TMP/asked"
printf '#!/bin/sh\necho "999.0.0 (Claude Code)"\n' > "$TMP/bin/claude"
chmod +x "$TMP/bin/npm" "$TMP/bin/claude" || fail "cannot enable the stand-ins"

echo "every registry lookup fails and is counted; run the updater's plugin-update test"
rc=0
PATH="$TMP/bin:$PATH" CLAUDE_BIN="$TMP/bin/claude" bash scripts/test-himmel-update-plugin-update.sh >"$TMP/out" 2>&1 || rc=$?
[ "$rc" -eq 0 ] || fail "the plugin-update test did not pass"
[ ! -s "$TMP/asked" ] || fail "the test asked the package registry for a version"
echo "the test passed and never asked the registry"
echo "EVIDENCE-CLAIM holds"
