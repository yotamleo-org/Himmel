#!/usr/bin/env bash
# evidence: The control migration populates 18 STRICT tables, permits API siblings, rejects a second sign-in and binds every hold to its admission.
# not-shown: Ed25519 verification, the pin, live providers, the Keychain and the eventual route cutover.
# billed-exempt: Check 25 uses Python's in-memory SQLite with the embedded migration and synthetic rows only.
# mutate: scripts/himmel/test-controlplane.sh::q("PRAGMA foreign_keys=ON")
set -uo pipefail
cd "${EVIDENCE_REPO:-.}" || exit 2
ddl=controlplane/internal/store/control/schema.sql
command -v python3 >/dev/null || exit 2
python3 -I -c 'import sqlite3, sys; sys.exit(0 if sqlite3.sqlite_version_info >= (3, 37) else 2)' || exit 2
if [ ! -f "$ddl" ]; then
    echo 'EVIDENCE-CLAIM fails: control migration missing'
    exit 1
fi
if ! bash scripts/himmel/test-controlplane.sh --schema-only; then
    echo 'EVIDENCE-CLAIM fails: control schema invariant failed'
    exit 1
fi
echo 'EVIDENCE-CLAIM holds'
