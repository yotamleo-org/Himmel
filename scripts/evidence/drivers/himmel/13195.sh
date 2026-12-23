#!/usr/bin/env bash
# evidence: gcp-worker.sh renders a bootstrap that links bunx beside bun and retries a secret binding that hits an HTTP 409 policy conflict, and the graph-choices cron runner finds the claude chosen at arm even when another one sits beside bun.
# verify: fix
# mutate: scripts/station-ops/gcp-worker.sh::elif [ "$1" = secrets ]
# not-shown: a real GCP VM and live IAM conflicts; gcloud is a stub that rejects the first binding (https://cloud.google.com/iam/docs/retry-strategy)
# not-shown: a real cron fire; the generated runner's PATH lines are evaluated directly (https://man7.org/linux/man-pages/man5/crontab.5.html)
set -u
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

t="$(mktemp -d "${TMPDIR:?}/ev-13195.XXXXXX")" || fail setup-scratch # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$t"' EXIT
mkdir -p "$t/tools" "$t/picked" "$t/bunhome" "$t/home" "$t/prov" || fail setup-dirs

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
cat >"$t/tools/crontab" <<'STUB'
#!/bin/sh
case "$1" in
    -l) [ -f "$CRON_FILE" ] && cat "$CRON_FILE" || { echo "no crontab for tester" >&2; exit 1; } ;;
    -) cat >"$CRON_FILE" ;;
esac
STUB
printf '#!/bin/sh\nexit 0\n' >"$t/tools/graphify"
for f in tools/node picked/claude bunhome/claude bunhome/bun; do cp "$t/tools/graphify" "$t/$f"; done
chmod +x "$t/gcloud" "$t"/tools/* "$t/picked/claude" "$t/bunhome/claude" "$t/bunhome/bun" || fail setup-fakes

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

env -i PATH="$t/tools:$t/picked:$t/bunhome:$PATH" HOME="$t/home" TMPDIR="$t" HIMMEL_PROVENANCE_DIR="$t/prov" CRON_FILE="$t/cron" \
    GRAPH_CHOICES_CRONTAB="$t/tools/crontab" GRAPH_CHOICES_BAT_DIR="$t/bat" bash scripts/graphify/graph-choices-cadence.sh arm >"$t/out" 2>&1
rc=$?
runner_path="$(grep '^export PATH=' "$t/bat/graph-choices.sh" 2>/dev/null)"
resolved="$(env -i PATH=/usr/bin:/bin sh -c "$runner_path
command -v claude")"
which=another
[ "$resolved" != "$t/picked/claude" ] || which=chosen
echo "3. arm: exit $rc; the runner finds the $which claude"
[ "$rc" = 0 ] && [ "$resolved" = "$t/picked/claude" ] || fail runner-picks-the-wrong-claude

echo "EVIDENCE-CLAIM holds"
