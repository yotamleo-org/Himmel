#!/usr/bin/env bash
# evidence: gcp-worker.sh renders a bootstrap that links bunx beside bun and retries a secret binding that hits an HTTP 409 policy conflict.
# verify: fix
# mutate: scripts/station-ops/gcp-worker.sh::elif [ "$1" = secrets ]
# not-shown: a real GCP VM and live IAM conflicts; gcloud is a stub that rejects the first binding (https://cloud.google.com/iam/docs/retry-strategy)
set -u
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

t="$(mktemp -d "${TMPDIR:?}/ev-13195.XXXXXX")" || fail setup-scratch # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$t"' EXIT
mkdir -p "$t/home" || fail setup-dirs

cat >"$t/gcloud" <<'STUB'
#!/usr/bin/env bash
case "$*" in
    *"secrets add-iam-policy-binding"*)
        echo bind >>"$STUB_DIR/calls"
        [ -e "$STUB_DIR/bound" ] || { : >"$STUB_DIR/bound"; echo "ERROR: HTTPError 409: There were concurrent policy changes." >&2; exit 1; } ;;
    *"service-accounts describe"*) echo "ERROR: NOT_FOUND" >&2; exit 1 ;;
    *"instances describe"*) echo "ERROR: the resource was not found" >&2; exit 1 ;;
esac
STUB
chmod +x "$t/gcloud" || fail setup-fakes

worker() {
    env -i PATH="$PATH" HOME="$t/home" TMPDIR="$t" GCLOUD="$t/gcloud" STUB_DIR="$t" GCP_WORKER_SA_SLEEP=0 \
        bash scripts/station-ops/gcp-worker.sh --project demo-proj-123 "$@" >"$t/out" 2>&1
    rc=$?
}

worker --dry-run up
links="$(grep -cxF 'ln -sfn bun /usr/local/bin/bunx' "$t/out")"
echo "1. dry-run up: exit $rc, bunx link lines in the bootstrap: $links"
[ "$rc" = 0 ] && [ "$links" = 1 ] || fail bootstrap-does-not-link-bunx

worker up
binds="$(grep -c '^bind$' "$t/calls")"
grep -E '^(ERROR|gcp-worker):' "$t/out"
echo "2. up with the first binding refused by a 409: exit $rc, binding calls $binds"
[ "$rc" = 0 ] && [ "$binds" = 2 ] || fail binding-conflict-not-retried

echo "EVIDENCE-CLAIM holds"
