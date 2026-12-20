#!/usr/bin/env bash
# Promise: Concurrent ledger writes stay private and display queries cannot modify telemetry.
# Platform guard: Linux and macOS, Bash 3.2+, Go and Python 3.
set -uo pipefail
cd "$(dirname "$0")/../../controlplane" || exit 1

if [ "${1:-}" != --evidence ]; then
    export GOTOOLCHAIN=local
    if ! awk -v have="$(cd / && go env GOVERSION 2>/dev/null)" '$1 == "go" { sub(/^go/, "", have); split(have, h, "."); split($2, n, "."); for (i = 1; i <= 3; i++) if (h[i]+0 != n[i]+0) exit !(h[i]+0 > n[i]+0) }' go.mod; then
        command -v gcc >/dev/null || command -v clang >/dev/null || { echo "SKIP: no C compiler for go test -race"; exit 0; }
        image=docker.io/library/golang:1.27.5-alpine
        { [ "$(uname -s)" = Linux ] && podman image exists "$image" 2>/dev/null; } || { echo "SKIP: Go toolchain unavailable"; exit 0; }
        # shellcheck source=scripts/lib/prim.sh
        . ../scripts/lib/prim.sh || exit 1
        scratch="$(tmpdir)" || exit 1
        trap 'rm -rf "$scratch"' EXIT
        podman run --rm --pull=never --network=none "$image" tar -C /usr/local -cf - go | tar -C "$scratch" -xf - || exit 1
        export PATH="$scratch/go/bin:$PATH"
    fi
    go test -count=1 -race ./internal/ledger/... ./internal/telemetryread/... || exit 1
    graph=$(go list -f '{{.ImportPath}} {{join .Deps " "}}' ./internal/...) || exit 1
    awk '
        { sub(/^himmel\/controlplane\/internal\//, "", $1) }
        $1 ~ /^(ledger|telemetryread)$/ && / himmel\/controlplane\/internal\// { bad=1 }
        $1 ~ /^(quota|auth|sign|route)(\/|$)/ && $1 != "quota/attrib" &&
            / himmel\/controlplane\/internal\/telemetryread( |$)/ { bad=1 }
        bad { print "T11 forbidden dependency from " $1; exit 1 }
    ' <<<"$graph" || exit 1
fi

python3 -I - <<'PY'
from pathlib import Path
import re
import sqlite3
import tempfile
from urllib.parse import parse_qs

reader = Path("internal/telemetryread/reader.go").read_text()
query = re.search(r"const dailySQL = `([^`]+)`", reader)[1]
literal = re.search(r'const readOptions = ((?:"[^"]*"\s*\+?\s*)+)', reader)[1]
options = "".join(re.findall(r'"([^"]*)"', literal))
schema = Path("../scripts/telemetry/schema/002-v2-jsonl.sql").read_text()

with tempfile.TemporaryDirectory() as root:
    path = Path(root) / "himmel-telemetry.db"
    db = sqlite3.connect(path)
    db.executescript(schema)
    db.executescript("""
        INSERT INTO usage_daily_rollups VALUES
        ('2026-01-01','model','cli',1,0,2,90,10,5,0.5),
        ('2026-01-02','model','cli',1,1,1,20,10,5,0);
    """)
    db.close()
    db = sqlite3.connect(path.as_uri() + "?" + options, uri=True)
    db.executescript(";".join("PRAGMA " + value for value in parse_qs(options)["_pragma"]))
    rows = db.execute(query, ("2026-01-01", "2026-01-02")).fetchall()
    assert rows == [("2026-01-01", "model", "cli", 2, 90, 10, 5, 0, 0.5)], rows
    for sql in ("CREATE TEMP TABLE attempt(id)", "DELETE FROM usage_daily_rollups"):
        try:
            db.execute(sql)
        except sqlite3.OperationalError as exc:
            # Python < 3.11 exposes neither the error code nor the constant.
            if hasattr(exc, "sqlite_errorcode"):
                assert exc.sqlite_errorcode == sqlite3.SQLITE_READONLY, exc
            else:
                assert "readonly" in str(exc).lower(), exc
        else:
            raise AssertionError("write accepted")
        db.execute("PRAGMA query_only=0")
    db.close()
    print("Schema 002: one day selected, temporary and persistent writes refused")
PY
