#!/usr/bin/env bash
# evidence: gcp-worker.sh up rides out a new service account that has not propagated yet, retrying both the secret binding and the VM create, while any other error still fails on the first try.
# verify: fix
# mutate: scripts/station-ops/gcp-worker.sh:404
# not-shown: live GCP and its real propagation delay or error wording; gcloud is a stub that rejects each call once (https://cloud.google.com/iam/docs/access-change-propagation)
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

. scripts/lib/prim.sh || fail "cannot load scripts/lib/prim.sh"
t="$(tmpdir)" || fail "no scratch directory"
trap 'rm -rf "$t"' EXIT

cat > "$t/gcloud" <<'STUB'
#!/usr/bin/env bash
once() { [ -e "$STUB_DIR/$1" ] && return 0; : > "$STUB_DIR/$1"; echo "ERROR: $2" >&2; exit 1; }
case "$*" in
    *"secrets add-iam-policy-binding"*)
        echo bind >> "$STUB_DIR/calls"
        [ "$STUB_MODE" != denied ] || { echo "ERROR: PERMISSION_DENIED: setIamPolicy" >&2; exit 1; }
        once bound "Service account hw-x@demo-proj-123.iam.gserviceaccount.com does not exist." ;;
    *"instances create"*)
        echo create >> "$STUB_DIR/calls"
        once created "The resource 'hw-x@demo-proj-123.iam.gserviceaccount.com' of type 'serviceAccount' was not found." ;;
    *"service-accounts describe"*) echo "ERROR: NOT_FOUND" >&2; exit 1 ;;
    *"instances describe"*) echo "ERROR: the resource was not found" >&2; exit 1 ;;
esac
STUB
chmod +x "$t/gcloud"

up() {
    rm -f "$t/calls" "$t/bound" "$t/created"
    env -i PATH="$PATH" HOME="$t" TMPDIR="$t" GCLOUD="$t/gcloud" STUB_DIR="$t" STUB_MODE="$1" GCP_WORKER_SA_SLEEP=0 \
        bash scripts/station-ops/gcp-worker.sh --project demo-proj-123 up > "$t/out" 2>&1
    rc=$?
    binds="$(grep -c '^bind$' "$t/calls")"
    creates="$(grep -c '^create$' "$t/calls")"
}

echo "1. up, with the binding and the VM create each rejecting the new service account once"
up propagating
grep -E '^(ERROR|gcp-worker):' "$t/out"
echo "   exit $rc, binding calls $binds, create calls $creates"
[ "$rc" = 0 ] || fail "up gave up on a service account that had not propagated"
[ "$binds" = 2 ] && [ "$creates" = 2 ] || fail "expected one retry of each call"
grep -q 'retry 1 of 12' "$t/out" || fail "no retry notice"

echo "2. up, with the binding denied for another reason"
up denied
grep -E '^(ERROR|gcp-worker):' "$t/out"
echo "   exit $rc, binding calls $binds, create calls $creates"
[ "$rc" = 1 ] && [ "$binds" = 1 ] && [ "$creates" = 0 ] || fail "an unrelated error was not fatal at once"

echo "EVIDENCE-CLAIM holds"
