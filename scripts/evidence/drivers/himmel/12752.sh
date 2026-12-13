#!/usr/bin/env bash
# evidence: The dev contract receipt verifies after signing and rejects both a changed signature and a symlink to the original receipt.
# not-shown: The full dev-contract checkout, suite selection and PR metadata checks.
set -uo pipefail
umask 077

if [[ ! -f scripts/lib/dev-receipt.sh || ! -f scripts/ci/dev-contract.sh ]]; then
    echo 'EVIDENCE-CLAIM fails: dev contract or receipt library absent'
    exit 1
fi

setup_error() { echo 'Receipt fixture setup failed' >&2; exit 2; }
work=$(mktemp -d "${TMPDIR:?}/receipt.XXXXXX") || setup_error # prim-ok: isolated evidence sandbox
trap 'rm -rf "$work"' EXIT
# shellcheck source=scripts/lib/dev-receipt.sh
source scripts/lib/dev-receipt.sh || setup_error
dev_receipt_library > "$work/check.py" || setup_error
cat >> "$work/check.py" <<'PY' || setup_error
import sys

root = Path(sys.argv[1])
inputs = dict(H='fixture', required=['lint'])
completed = dict(lint=dict(head='fixture', status='passed', exit=0))

try:
    issuing = sys.argv[2] == 'issue'
    receipt = Receipt(root, issuing)
    if issuing:
        receipt.issue(inputs, completed)
        if stat.S_IMODE(receipt.path.parent.stat().st_mode) != 0o700:
            sys.exit(2)
    else:
        receipt.verify(inputs)
except ValueError as err:
    print(err)
    sys.exit(1)
except OSError:
    sys.exit(2)
PY

run_receipt() { python3 -I "$work/check.py" "$work" "$1"; }
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
reject() {
    local result rc=0
    result=$(run_receipt verify) || rc=$?
    [[ $rc == 1 && $result == *"$2"* ]] || {
        [[ $rc == 0 ]] || setup_error
        fail "$1 accepted"
    }
    echo "$1 rejected (exit $rc)"
}

run_receipt issue || setup_error
path="$work/dev-contract/receipt.json"
run_receipt verify || { [[ $? == 1 ]] || setup_error; fail "valid receipt rejected"; }
echo 'Signed receipt verified in private directory (0700)'

mv "$path" "$work/original" || setup_error
sed 's/"mac":"/"mac":"0/' "$work/original" > "$path" || setup_error
reject 'Changed signature' 'tampered receipt'
ln -sf "$work/original" "$path" || setup_error
reject 'Symlink to valid receipt' 'private receipt storage'
echo 'EVIDENCE-CLAIM holds'
