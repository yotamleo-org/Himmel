#!/usr/bin/env bash
# evidence: gcp-runners.sh reap deletes TERMINATED and over-age pool VMs, unattached himmel-ci disks and offline gcp runner registrations under the yotamleo-org/Himmel slug, keeps a fresh running VM, and --dry-run deletes nothing
# verify: fix
# mutate: scripts/ci/gcp-runners.sh::case "$status" in TERMINATED|STOPPED|SUSPENDED) reason="status $status" ;; esac
set -u
# not-shown: live GCP and a baked image running Check 25 on a GCP VM (https://cloud.google.com/sdk/gcloud/reference/compute/instances/delete); gcloud and gh are stubs here

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

tree="$PWD"
[ -f "$tree/scripts/ci/gcp-runners.sh" ] || fail "run this driver from the repository root"
w="$(mktemp -d "${TMPDIR:?}/ev-12944.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT

cat > "$w/gcloud" <<'STUB'
#!/usr/bin/env bash
printf 'GCLOUD %s\n' "$*" >> "$STUB_LOG"
case "$*" in
    *"instances list"*) cat "$STUB_INSTANCES" ;;
    *"disks list"*) printf 'himmel-ci-orphan us-central1-a\n' ;;
esac
exit 0
STUB
cat > "$w/gh" <<'STUB'
#!/usr/bin/env bash
printf 'GH %s\n' "$*" >> "$STUB_LOG"
case "$*" in *"actions/runners --jq"*) printf '4242\n' ;; esac
exit 0
STUB
chmod +x "$w/gcloud" "$w/gh" || fail "fixture stubs"
printf 'vm-fresh RUNNING us-central1-a 2099-01-01T00:00:00.000+00:00\nvm-old RUNNING us-central1-a 2020-01-01T00:00:00.000+00:00\nvm-dead TERMINATED us-central1-a 2099-01-01T00:00:00.000+00:00\n' > "$w/instances"
export GCLOUD="$w/gcloud" GH="$w/gh" STUB_LOG="$w/log" STUB_INSTANCES="$w/instances" GCP_RUNNERS_LOCK="$w/lock"
unset GCP_RUNNERS_REPO

echo "1. reap --dry-run changes nothing"
: > "$w/log"
bash "$tree/scripts/ci/gcp-runners.sh" reap --dry-run > "$w/dry.out" 2>&1 || { cat "$w/dry.out"; fail "reap --dry-run refused"; }
sed "s#$w/##g" "$w/dry.out"
grep -q 'instances delete\|disks delete\|-X DELETE' "$w/log" && fail "--dry-run executed a delete"

echo "2. reap"
: > "$w/log"
bash "$tree/scripts/ci/gcp-runners.sh" reap > "$w/reap.out" 2>&1 || { cat "$w/reap.out"; fail "reap refused"; }
cat "$w/reap.out"
bad=""
grep -q 'instances delete vm-dead ' "$w/log" || bad="$bad dead-vm-kept"
grep -q 'instances delete vm-old ' "$w/log" || bad="$bad old-vm-kept"
grep -q 'instances delete vm-fresh ' "$w/log" && bad="$bad fresh-vm-deleted"
grep -q 'disks delete himmel-ci-orphan ' "$w/log" || bad="$bad orphan-disk-kept"
grep -q 'GH api -X DELETE repos/yotamleo-org/Himmel/actions/runners/4242' "$w/log" || bad="$bad offline-runner-kept-or-wrong-slug" # env-literal-ok: the repo the reaper must default to
[ -z "$bad" ] || fail "$bad"
echo "EVIDENCE-CLAIM holds"
