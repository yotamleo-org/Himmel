#!/usr/bin/env bash
# Checks the title and the text of a pull request and names everything that is missing in one go.
set -uo pipefail

if [ "$#" -ne 2 ]; then
    echo 'Usage: check-pr-body-local.sh <title-file> <body-file>' >&2
    exit 2
fi
here=$(cd "$(dirname "$0")" && pwd) || exit 2
title=$(cat -- "$1" && printf x) || exit 2 # read-sink-ok: caller PR title file for local lint
title=${title%x}
title=${title%$'\n'}
title=${title%$'\r'}
bad=0
if [[ "$title" == *$'\n'* || "$title" == *$'\r'* || ! "$title" =~ [^[:space:]] ]]; then
    echo 'the title file needs one line: type(scope): [TICKET] what it does'
    bad=1
elif ! bash "$here/../lib/check-pr-title.sh" "$title" > /dev/null 2>&1; then
    echo "the title is not type(scope): [TICKET] what it does: $title"
    bad=1
fi
summary_rc=0
python3 -I "$here/../lib/pr_user_summary.py" "$2" || summary_rc=$?
[ "$summary_rc" -le 1 ] || { echo 'cannot run the user-summary check' >&2; exit 2; }
[ "$summary_rc" -eq 0 ] || bad=1
. "$here/../lib/review-default-base.sh" || exit 2
base=$(cr_default_base_ref) || { echo 'Cannot resolve the local origin default branch' >&2; exit 2; }
changed=$(git diff --no-renames --name-only "$base...HEAD") || exit 2
note_rc=0
python3 -I "$here/../lib/release_note.py" check "$2" <(printf '%s\n' "$changed") "$here/../release/audience.json" || note_rc=$?
[ "$note_rc" -le 1 ] || { echo 'cannot run the release-note check' >&2; exit 2; }
[ "$note_rc" -eq 0 ] || bad=1
if [ -n "$changed" ]; then
    need=$(bash "$here/../evidence/required.sh" decide --changed <(printf '%s\n' "$changed")) || exit 2
    if [ "$need" = 'evidence: required' ]; then
        proof_rc=0
        python3 -I "$here/../lib/pr_user_summary.py" --proof "$2" || proof_rc=$?
        [ "$proof_rc" -le 1 ] || { echo 'cannot run the proof check' >&2; exit 2; }
        [ "$proof_rc" -eq 0 ] || { echo "the body shows no proof: under '## Proof' write what the real thing did before and after, or one sentence that names the check that fits and why"; bad=1; }
    fi
fi
python3 -I - "$2" <<'PY' || bad=1
import re
import sys
from pathlib import Path

body = Path(sys.argv[1]).read_text(encoding="utf-8")
faults = []
if re.search(r"\{\{[^{}\n]+\}\}|<(?:summary\s+[^>\n]+|(?:ask|key|ticket|n|proof|describe|insert|one line)\b[^>\n]*)>|\b(?:TODO|TBD)\b", body, re.I):
    faults.append("the body still holds a placeholder of the template")

print("\n".join(faults), end="\n" if faults else "")
sys.exit(bool(faults))
PY
exit "$bad"
