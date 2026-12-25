#!/usr/bin/env bash
# evidence: The updater's version-report test passes when the package registry cannot be reached (https://github.com/yotamleo-org/Himmel).
# verify: fix
# mutate: scripts/test-himmel-update-versions.sh::STUB_CLAUDE_LATEST:-0.0.1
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
cat > "$TMP/bin/npm" <<'EOF' || fail "cannot write the npm stand-in"
#!/bin/sh
[ "$1" = view ] && exit 1
[ "$1" = --version ] && echo 11.0.0
exit 0
EOF
printf '#!/bin/sh\necho "999.0.0 (Claude Code)"\n' > "$TMP/bin/claude"
chmod +x "$TMP/bin/npm" "$TMP/bin/claude" || fail "cannot enable the stand-ins"

echo "the registry lookup fails; run the version-report test"
rc=0
PATH="$TMP/bin:$PATH" CLAUDE_BIN="$TMP/bin/claude" bash scripts/test-himmel-update-versions.sh >"$TMP/out" 2>&1 || rc=$?
grep -E 'FAIL: current: rc|FAIL: claude' "$TMP/out" | head -5
[ "$rc" -eq 0 ] || fail "the version-report test did not pass"
echo "the version-report test passed"
echo "EVIDENCE-CLAIM holds"
