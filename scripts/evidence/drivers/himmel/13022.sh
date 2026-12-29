#!/usr/bin/env bash
# evidence: The display query selects only the requested day from schema 002 and its SQLite options refuse temporary and persistent writes.
# not-shown: Go driver behavior, live telemetry, ledger durability and concurrency are outside this SQLite fixture.
# billed-exempt: Local SQLite fixture with synthetic usage only.
# mutate: scripts/himmel/test-ledger-telemetryread.sh::db.executescript(";".join("PRAGMA " + value for value in parse_qs(options)["_pragma"]))
set -uo pipefail
cd "${EVIDENCE_REPO:-.}" || exit 1
if [ ! -f controlplane/internal/telemetryread/reader.go ]; then
    echo 'EVIDENCE-CLAIM fails: telemetry reader missing'
    exit 1
fi
if ! bash scripts/himmel/test-ledger-telemetryread.sh --evidence; then
    echo 'EVIDENCE-CLAIM fails: SQLite display contract broken'
    exit 1
fi
echo 'EVIDENCE-CLAIM holds'
