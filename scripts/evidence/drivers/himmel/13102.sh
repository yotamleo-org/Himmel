#!/usr/bin/env bash
# verify: feature
# evidence: A signed live receipt written for a change is accepted for that change, and is refused once the change's own runtime file is edited, so a receipt cannot vouch for code it never ran against; the builder-vm-loop clone slots, hardened sync and session limit from the earlier slice still pass.
# mutate: scripts/verify/live-receipt.sh::[ "$(jq -r '.own_sha256' <<<"$json")" = "$own" ]
# not-shown: a receipt made on a real VM (this uses a scratch repository and a scratch signing key), the wiring into the prove and prepublish gates (https://www.rfc-editor.org/rfc/rfc2104), and a real VirtualBox or Tart guest for the builder-vm-loop rows, which run against a fake VBoxManage, lease, guest-exec and ssh (https://www.virtualbox.org/manual/).
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/verify/live-receipt.sh ] || fail "no live-receipt.sh at this ref"
[ -f scripts/vm/test-builder-vm-loop.sh ] || fail "no builder-vm-loop suite at this ref"
LR="$PWD/scripts/verify/live-receipt.sh"

echo "0. bash scripts/vm/test-builder-vm-loop.sh"
out="$(bash scripts/vm/test-builder-vm-loop.sh 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E '^(FAIL|builder-vm-loop:)'
echo "   exit $rc"
for row in "start: the first clone is himmel-bvl-1" "start: second session takes the other slot" "sync: mode change is sent" \
    "sync: dangling link is sent as a link" "start: a tracked secret name refuses" "limit: sync after it exits 4"; do
    printf '%s\n' "$out" | grep -qxF "PASS $row" || fail "no passing row: $row"
done
[ "$rc" -eq 0 ] || fail "the builder-vm-loop suite failed"

work="$(mktemp -d "${TMPDIR:-$HOME}/ev13102.XXXXXX")" || fail "no scratch folder" # prim-ok: hermetic driver scratch under the sandbox HOME
trap 'rm -rf -- "$work"' EXIT
export HOME="$work/home" GIT_CONFIG_GLOBAL="$work/gitconfig" GIT_CONFIG_NOSYSTEM=1
mkdir -p "$HOME/.config/himmel" || fail "cannot make the scratch home"
openssl rand -hex 32 >"$HOME/.config/himmel/go-hmac.key" || fail "cannot make a scratch signing key"
git config --file "$GIT_CONFIG_GLOBAL" user.name t
git config --file "$GIT_CONFIG_GLOBAL" user.email t
git config --file "$GIT_CONFIG_GLOBAL" commit.gpgsign false

R="$work/repo"
top=scripts
CHECK="$top/evidence/drivers/live/c.sh"
OWN="$top/vm/own.sh"
commit_all() { git -C "$R" add -A || return 1; git -C "$R" commit -q -m "$1"; }
mkdir -p "$R" || fail "cannot make the scratch repository folder"
git init -q "$R" || fail "cannot start the scratch repository"
printf 'readme\n' >"$R/README.md"
commit_all base || fail "cannot commit the base"
base="$(git -C "$R" rev-parse HEAD)"
mkdir -p "$R/scripts/vm" "$R/scripts/evidence/drivers/live"
printf '#!/usr/bin/env bash\necho own\n' >"$R/$OWN"
printf '#!/usr/bin/env bash\necho check\n' >"$R/$CHECK"
commit_all change || fail "cannot commit the change"
head="$(git -C "$R" rev-parse HEAD)"

echo "1. sign a receipt for a change that touches scripts/vm/own.sh"
own="$(bash "$LR" own --repo "$R" --key DEMO-9001 --base "$base" --tip "$head")"
rc=$?
echo "   own exit $rc"
[ "$rc" -eq 0 ] && [ -n "$own" ] || fail "the change's own runtime files were not named (exit $rc)"
blob="$(git -C "$R" rev-parse "$head:$CHECK")"
jq -n --arg head "$head" --arg base "$base" --arg own "$own" --arg cp "$CHECK" --arg blob "$blob" \
    '{schema:1,key:"DEMO-9001",target:"full_vm",backend:"vbox",head:$head,base:$base,own_sha256:$own,check_path:$cp,check_blob:$blob,runs_on:"station",image:"ubuntu_new@suite-ready-v4",rc_before:1,rc_after:0,teardown:"ok",started:"2026-01-01T00:00:00Z",ended:"2026-01-01T00:05:00Z",cost_usd:0}' >"$work/receipt.json" || fail "cannot build the receipt"
bash "$LR" write --file "$work/receipt.json" >/dev/null
rc=$?
echo "   write exit $rc"
[ "$rc" -eq 0 ] || fail "the receipt was not written (exit $rc)"

echo "2. verify the receipt against the same change"
out="$(bash "$LR" verify --repo "$R" --key DEMO-9001 --target full_vm --base "$base" --tip "$head" 2>&1)"
rc=$?
echo "   verify exit $rc"
[ "$rc" -eq 0 ] || fail "a receipt for the unchanged change was refused (exit $rc): $out"

echo "3. edit scripts/vm/own.sh in a new commit and verify again"
printf 'echo edited\n' >>"$R/$OWN"
commit_all edit || fail "cannot commit the edit"
tip="$(git -C "$R" rev-parse HEAD)"
out="$(bash "$LR" verify --repo "$R" --key DEMO-9001 --target full_vm --base "$base" --tip "$tip" 2>&1)"
rc=$?
echo "   verify exit $rc"
[ "$rc" -eq 1 ] || fail "a receipt still vouched for an edited runtime file (exit $rc)"

echo "EVIDENCE-CLAIM holds"
