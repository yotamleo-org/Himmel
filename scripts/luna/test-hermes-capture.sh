#!/usr/bin/env bash
# Invented Hermes stores only. Run with bash scripts/luna/test-hermes-capture.sh.
set -uo pipefail

backfill="$(dirname "$0")/backfill-sessions.sh"
fixture="$(mktemp -d -t hermes-capture.XXXXXXXX)" || exit 1
trap 'rm -rf -- "$fixture"' EXIT
fail() {
    printf 'FAIL at line %s\n%s\n' "${BASH_LINENO[0]}" "${result:-} ${dry:-} ${real:-} ${again:-}" >&2
    exit 1
}
fixture="$(cd "$fixture" && pwd -P)" || fail
export HOME="$fixture/home"
export HERMES_HOME="$HOME/.hermes/profiles/himmel_agent"
mkdir -p "$HERMES_HOME" "$fixture/work" "$fixture/work/phi" "$fixture/work/salus" "$fixture/vault" || fail

python3 -I - "$fixture" <<'PY' || fail
import os
import sqlite3
import sys
from pathlib import Path

root = Path(sys.argv[1])
profiles = root / "home/.hermes/profiles"
for profile in ("himmel_agent", "unknown", "salus", "phi"):
    home = profiles / profile
    home.mkdir(exist_ok=True)
    db = sqlite3.connect(home / "state.db")
    if profile == "himmel_agent":
        wal_db = db
        if wal_db.execute("PRAGMA journal_mode = WAL").fetchone() != ("wal",):
            raise RuntimeError("fixture requires WAL mode")
    with db:
        db.executescript("""
            CREATE TABLE sessions (id TEXT PRIMARY KEY, cwd TEXT, profile_name TEXT,
                                   started_at REAL, ended_at REAL, git_repo_root TEXT);
            CREATE TABLE messages (id INTEGER PRIMARY KEY, session_id TEXT, role TEXT,
                                   content TEXT, timestamp REAL, active INTEGER DEFAULT 1,
                                   tool_calls TEXT);
        """)
        rows = [("one", "work", profile), ("two", "work", profile)]
        if profile == "himmel_agent":
            rows += [("private", "work/phi", profile), ("medical", "work/salus", profile),
                     ("missing", "unknown-folder", profile), ("foreign", "work", "unknown")]
        for i, (session, cwd, owner) in enumerate(rows):
            db.execute("INSERT INTO sessions VALUES (?, ?, ?, ?, ?, ?)",
                       (session, str(root / cwd), owner, 1700000000 + i, 1700001000 + i, None))
            db.execute("INSERT INTO messages (session_id, role, content, timestamp) VALUES (?, ?, ?, ?)",
                       (session, "assistant", f"Invented final reply {session}", 1700000900 + i))
            db.execute("INSERT INTO messages (session_id, role, content, timestamp) VALUES (?, ?, ?, ?)",
                       (session, "assistant", "\u00a0\n", 1700000901 + i))
    if profile != "himmel_agent":
        db.close()
alias = profiles / "link"
alias.mkdir()
(alias / "state.db").symlink_to(profiles / "himmel_agent/state.db")
if (profiles / "himmel_agent/state.db-wal").stat().st_size <= 32:
    raise RuntimeError("fixture WAL has no frames")
os._exit(0)
PY

common=(--hermes-dir "$HOME/.hermes" --hermes-profile himmel_agent --hermes-profile link
    --state-file "$fixture/ledger.json" --luna-vault-path "$fixture/vault")
finalize() {
    printf '{"hook_event_name":"on_session_finalize","session_id":"%s","profile":"himmel_agent","cwd":"/untrusted"}\n' "$1" |
        bash "$backfill" --hermes-finalize "${common[@]}"
}

if result="$(bash "$backfill" --source hermes --hermes-profile $'himmel_agent\nunknown' "${common[@]}" 2>&1)"; then
    fail
fi
[[ "$result" == *'--hermes-profile requires one profile name'* ]] || fail

result="$(finalize one)" || fail
[[ "$result" == *'backfill[hermes]: new=1 '* ]] || fail
grep -rq -F 'Invented final reply one' "$fixture/vault/sessions" || fail
result="$(finalize one)" || fail
[[ "$result" == *'backfill[hermes]: new=0 already-in-ledger=1 '* ]] || fail
for rejected in private medical missing foreign; do
    result="$(finalize "$rejected")" || fail
    [[ "$result" == *'new=0 '* && "$result" == *'scope-skip=1'* ]] || fail
done
alias_log="$(bash "$backfill" --source hermes --all --dry-run --hermes-dir "$HOME/.hermes" --hermes-profile link 2>&1)" || fail
[[ "$alias_log" == *'Hermes store unavailable for profile link'* && "$alias_log" == *'new=0 '* ]] || fail
dry="$(bash "$backfill" --source hermes --all --dry-run "${common[@]}")" || fail
[[ "$dry" == *'backfill[hermes]: new=1 already-in-ledger=1 '* && "$dry" == *'scope-skip=8'* ]] || fail
[[ "$(find "$fixture/vault" -name '*.md' | wc -l)" -eq 1 ]] || fail
real="$(bash "$backfill" --source hermes --all "${common[@]}")" || fail
[[ "$dry" == "$(printf '%s\n' "$real" | head -n 2)" ]] || fail
grep -rq -F 'Invented final reply two' "$fixture/vault/sessions" || fail
again="$(bash "$backfill" --source hermes --all "${common[@]}")" || fail
[[ "$again" == *'backfill[hermes]: new=0 already-in-ledger=2 '* ]] || fail
[[ "$(find "$fixture/vault" -name '*.md' | wc -l)" -eq 2 ]] || fail
printf '%s\n' 'PASS: Hermes finalize, scope controls, dry-run parity and shared ledger'
