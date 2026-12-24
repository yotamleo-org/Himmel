#!/usr/bin/env bash
# verify: fix
# mutate: scripts/handover/chief-kit/billed-bypass-req.sh::ids=$(for f in
# evidence: The billed-run helper files a go-code request for the current Claude opus of the model registry, and the queue's own request check accepts it.
# not-shown: a go code sent to the operator and a paid run starting on it; the running daemon is never started (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
kit=scripts/handover/chief-kit
helper="$kit/billed-bypass-req.sh"
[ -f "$helper" ] || fail "no helper at this ref"

. scripts/lib/prim.sh || fail "no prim.sh"
tmp=$(tmpdir) || fail "no scratch directory"
tmp=$(cd "$tmp" && pwd -P) || fail "no scratch directory"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/home" "$tmp/bucket/bypass-queue" || fail "no scratch directory"
export HOME="$tmp/home"
unset SUPPORTED_MODELS_FILE

opus=$(bash scripts/lib/supported-models.sh list --current --family opus | sed -n 1p)
[ -n "$opus" ] || fail "the registry names no current opus"
brief="$tmp/bucket/TEST-7-N7-x.md"
printf '# fixture resume brief\n' > "$brief"
printf 'exit 0\n' > "$tmp/lint.sh"

echo "1. ask for a billed run on the current opus of the registry"
BILLED_BYPASS_BRIEF_LINT="$tmp/lint.sh" bash "$helper" --bucket "$tmp/bucket" --brief "$brief" \
    --chief chief-A --model "$opus" --decision 921 --line 'HIMMEL_BILLED_OK=1 bash run.sh' >"$tmp/filed"
rc=$?
[ "$rc" -eq 0 ] || fail "the helper exited $rc"
queue="$tmp/bucket/bypass-queue"
req="$queue/TEST-7-N7-x.req"
grep -qxF "model=$opus" "$req" || fail "the request does not name $opus"
echo "   filed, and it names that model"

echo "2. the queue's own request check"
answer=$(bash scripts/station-ops/bypass-launchd.sh --check --bucket "$tmp/bucket" --request "$req" 2>&1 | sed -n 1p)
[ "$answer" = accepted ] || fail "the queue answers: $answer"
echo "EVIDENCE-CLAIM holds"
