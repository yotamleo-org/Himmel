#!/usr/bin/env bash
# evidence: a ready check refuses a config UI change whose required browser journey did not pass at the head, even under an evidence opt-out
# verify: feature
# mutate: scripts/handover/chief-kit/ready-check.sh::echo "[FAIL] 25e. $c25e_why"
set -u
# not-shown: the real Actions API (https://docs.github.com/en/rest/actions/workflow-runs), a real browser run and the VM receipts; a stub gh and fixture repositories stand in

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

ROOT="${EVIDENCE_REPO:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
suite=scripts/handover/chief-kit/test-ready-check-25e.sh
[ -f "$ROOT/$suite" ] || fail "no 25e suite in the tree under test"
fx="$(mktemp -d "${TMPDIR:?}/ev-13043.XXXXXX")" || fail "no fixture dir" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf -- "$fx"' EXIT
mkdir -p "$fx/copy" || fail "no copy dir"
cp -a "$ROOT/." "$fx/copy/" || fail "cannot copy the tree"
rm -rf -- "$fx/copy/.git"
git -C "$fx/copy" init -q || fail "cannot init the copy"
git -C "$fx/copy" add -A || fail "cannot stage the copy"
git -C "$fx/copy" -c user.name=e -c user.email=e@e commit -q -m copy || fail "cannot commit the copy"

out="$(cd "$fx/copy" && CASES=25e-optout-ui TMPDIR="$fx" bash "$suite" 2>&1)"
printf '%s\n' "$out" | grep -F '25e-optout-ui'
printf '%s\n' "$out" | grep -qx 'ok - 25e-optout-ui control: 25e PASS' || fail "the passing journey control did not pass"
printf '%s\n' "$out" | grep -qx 'ok - 25e-optout-ui' || fail "the failed journey was not refused"
echo "EVIDENCE-CLAIM holds"
