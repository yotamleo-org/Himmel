#!/usr/bin/env bash
# evidence: what is typed to a chief is stored once and word for word, readable by its owner only, and is never done without a place to look
# verify: feature
# mutate: scripts/handover/chief-kit/remarks.py::owner_only(real)
# not-shown: the first run on the station's own T3 store and handover bucket, https://github.com/yotamleo-org/Himmel
set -u

fail() { echo "EVIDENCE-CLAIM fails: $(printf '%s' "$1" | tr '\n' ' ')"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

[ -f scripts/handover/chief-kit/remarks.py ] || fail "remarks.py missing from the checkout"

echo "the command against made-up messages in a made-up T3 store"
out="$(python3 scripts/handover/chief-kit/test-remarks.py -v 2>&1)" || fail "$(printf '%s\n' "$out" | grep -E '^(FAIL|ERROR):' | head -3)"
printf '%s\n' "$out" | grep -E '^test_.* ok$|^OK'

echo "EVIDENCE-CLAIM holds"
