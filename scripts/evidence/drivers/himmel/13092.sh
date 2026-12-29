#!/usr/bin/env bash
# evidence: himmel-secrets run-helper starts an operator-approved helper with only its approved keys, and refuses the same helper once its script changes
# verify: feature
# mutate: scripts/lib/himmel-secrets-helpers.sh::[ -n "$_hs_vnow" ] && [ "$_hs_vnow" = "$3" ] || { printf 'himmel-secrets: sha256 of %s differs from the approved one; refusing to run helper %s\n' "$2" "$1" >&2; return 1; }
# not-shown: https://github.com/yotamleo-org/Himmel
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
HS=scripts/lib/himmel-secrets
[ -f "$HS" ] || fail "no himmel-secrets at this ref"

w="$(mktemp -d "${TMPDIR:?}/ev-helper.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

clear_markers=(-u CLAUDECODE -u AI_AGENT -u CLAUDE_PID -u HIMMEL_CONSOLE_LEG)
for v in $(compgen -v CLAUDE_CODE_); do clear_markers+=(-u "$v"); done

export HIMMEL_CONFIG_DIR="$w/conf"
export HIMMEL_APPROVED_HELPERS_FILE="$w/reg/approved-helpers.json"
export DRV_A=one-v
export DRV_B=two-v

helper="$w/helper.sh"
out="$w/out"
cat > "$helper" <<'SH'
#!/usr/bin/env bash
printf '%s|%s\n' "${DRV_A:-}" "${DRV_B:-}" > "$1"
SH
chmod 755 "$helper"

echo "1. the operator approves the helper for DRV_A only"
env "${clear_markers[@]}" bash "$HS" approve-helper drv "$helper" --keys DRV_A >/dev/null || fail "the operator could not approve the helper"

echo "2. an agent session runs the approved helper"
CLAUDECODE=1 bash "$HS" run-helper drv -- "$out" || fail "the approved helper did not run"
got="$(cat "$out" 2>/dev/null)"
echo "   helper saw: $got"
[ "$got" = "one-v|" ] || fail "the helper saw '$got', not only its approved key"

echo "3. a line is appended to the approved script"
printf '# extra\n' >> "$helper"
rm -f "$out"
CLAUDECODE=1 bash "$HS" run-helper drv -- "$out" 2>/dev/null
rc=$?
echo "   run-helper exit $rc"
[ "$rc" -ne 0 ] || fail "run-helper started a script that changed after approval"
[ ! -e "$out" ] || fail "the tampered script ran"

echo "the approved helper ran with one key; the changed script was refused and did not start"
echo "EVIDENCE-CLAIM holds"
