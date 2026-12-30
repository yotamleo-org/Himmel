#!/usr/bin/env bash
# evidence: the tests of the station grant pass on a machine whose new files are group-writable (umask 002), as they do under umask 022.
# not-shown: the other tests of the paid model calls that use the same helper, and hosted CI.
# mutate: scripts/api-lane/station-fallback.test.mjs::writeFileSync(config, raw, { mode: 0o600 });
set -Euo pipefail
trap 'exit 2' ERR

repo="${EVIDENCE_REPO:-$PWD}"
cd "$repo" || exit 2
for mask in 022 002; do
    if out="$(umask "$mask"; node --test --test-reporter=tap scripts/api-lane/station-fallback.test.mjs 2>&1)"; then
        echo "umask $mask: the station grant tests pass"
    else
        printf '%s\n' "$out"
        echo "EVIDENCE-CLAIM fails: the station grant tests fail under umask $mask"
        exit 1
    fi
done
echo "EVIDENCE-CLAIM holds"
