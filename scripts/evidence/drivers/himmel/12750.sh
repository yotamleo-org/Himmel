#!/usr/bin/env bash
# evidence: a Codex floor policy (no danger-full-access, no approval never, hooks on) can now be installed and verified, and the installer never overwrites a differing policy.
# not-shown: the real codex binary enforcing the policy, which this sandbox does not hold; scripts/codex/test-install-codex-floor.sh runs that offline on a station, and the root install into /etc/codex is an operator step
set -u

s=scripts/codex/install-codex-floor.sh
if [ ! -f "$s" ]; then
    echo "EVIDENCE-CLAIM fails: no Codex floor installer in this tree"
    exit 1
fi

w="$(mktemp -d "${TMPDIR:?}/ev-12750.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
bad=""

run() {
    want="$1"
    shift
    echo
    echo "\$ install-codex-floor.sh $(printf '%s ' "$@" | sed "s#$w#<scratch>#g")"
    bash "$s" "$@" >"$w/out" 2>&1
    rc=$?
    sed "s#$w#<scratch>#g; s#$PWD#<repo>#g; s/^/   /" "$w/out"
    echo "   exit $rc"
    [ "$rc" -eq "$want" ] || bad="$bad [$*:$rc]"
}

run 1 --verify --dest "$w/etc"
run 0 --dest "$w/etc"
echo
echo "== the installed policy"
grep -v '^#' "$w/etc/requirements.toml" | sed 's/^/   /'
for line in 'allowed_approval_policies = ["on-request", "untrusted"]' 'allowed_sandbox_modes = ["read-only", "workspace-write"]' 'hooks = true'; do
    grep -qxF -- "$line" "$w/etc/requirements.toml" || bad="$bad missing:$line"
done
run 0 --verify --dest "$w/etc"

echo
echo "== a policy someone else wrote is left alone"
echo 'allowed_sandbox_modes = ["read-only"]' >"$w/etc/requirements.toml"
run 1 --dest "$w/etc"
grep -qxF 'allowed_sandbox_modes = ["read-only"]' "$w/etc/requirements.toml" || bad="$bad differing-file-changed"
run 1 --verify --dest "$w/etc"

echo
if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad" | sed "s#$w#<scratch>#g"
exit 1
