#!/usr/bin/env bash
# evidence: The offline replay eval prints acceptance pass only when its conditions hold, and a thirteenth unread pull request alone flips a perfect run from pass to fail.
# verify: feature
# mutate: scripts/cr/evidence-replay-eval.py::UNREAD_MAX = 12
# not-shown: the live replay over the merged-PR corpus, which needs gh (https://cli.github.com/manual/gh_pr_list) and the paid critic rows on a test VM, and is proven offline by scripts/cr/test-evidence-replay-eval.sh
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/cr/evidence-replay-eval.py ] || fail "no replay eval at this ref"
anchor="$PWD"
work="$(mktemp -d "${TMPDIR:?}/ev-12925.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$work"' EXIT

python3 -I - "$work" <<'PY'
import json, subprocess, sys
work = sys.argv[1]
def blob(rel):
    return subprocess.run(['git', 'hash-object', rel], stdout=subprocess.PIPE, universal_newlines=True, check=True).stdout.strip()
def rows(unread):
    out = []
    for i in range(3):
        out.append({'id': 'r%d' % i, 'kind': 'real', 'genuine': 'yes', 'fake_kind': '-', 'replay': 'pass', 'flagged': False, 'paid': 0})
    for i in range(4):
        out.append({'id': 'f%d' % i, 'kind': 'fake', 'genuine': '-', 'fake_kind': 'x', 'replay': 'fail', 'flagged': True, 'paid': 0})
    for i in range(unread):
        out.append({'id': 'u%d' % i, 'kind': 'real', 'genuine': 'yes', 'fake_kind': '-', 'replay': 'unread', 'flagged': None, 'paid': 0})
    return out
for name, unread in (('twelve', 12), ('thirteen', 13)):
    judge = [dict(r, replay=None, flagged=False) for r in rows(unread)]
    doc = {'corpus_sha': 'x', 'verify_blob': blob('scripts/evidence/verify.py'), 'rubric_blob': blob('scripts/handover/perspectives/evidence-claim.md'), 'arms': {'option-c': {'rows': rows(unread), 'paid': 0}, 'judge-only': {'rows': judge, 'paid': 0}}}
    json.dump(doc, open('%s/%s.json' % (work, name), 'w'))
PY

report() {
    mkdir -p "$work/$1"
    cp "$work/$1.json" "$work/$1/merged.json"
    python3 -I scripts/cr/evidence-replay-eval.py --report --out-dir "$work/$1" --report-file "$work/$1/report.json" --anchor "$anchor" 2>&1
}

echo "1. twelve unread pull requests, every fake caught, no false bounce"
out12="$(report twelve)"
printf '%s\n' "$out12"
echo "2. the same run with a thirteenth unread pull request"
out13="$(report thirteen)"
printf '%s\n' "$out13"

grep -qx 'acceptance: pass' <<< "$out12" || fail "twelve unread did not pass"
grep -qx 'acceptance: fail' <<< "$out13" || fail "thirteen unread did not fail"
grep -q 'reason: unread 13 exceeds 12' <<< "$out13" || fail "the refusal does not name the unread count"
echo "EVIDENCE-CLAIM holds"
