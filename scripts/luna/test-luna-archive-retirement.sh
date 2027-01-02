#!/usr/bin/env bash
# Promise: retiring the luna-archive collection never re-registers it, admits exactly the curated spec paths, and the egress gate keeps its corpus mapping until both the config and the active database rows are free of it.
# Platform guard (posix-bash): POSIX bash 3.2+.
# test-luna-archive-retirement.sh - acceptance harness (B2 plan I3) over luna-index-hygiene.sh, qmd-collection-files.py, qmd-jina-gate.mjs and qmd-reindex.sh on synthetic configs and databases.
set -uo pipefail
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
HYGIENE="$REPO/scripts/luna/luna-index-hygiene.sh"
HELPER="$REPO/scripts/lib/qmd-collection-files.py"
REINDEX="$REPO/scripts/luna/qmd-reindex.sh"
PASS=0; FAIL=0
W="$(mktemp -d -t luna-archive-retirement.XXXXXX)" || exit 1
W="$(cd "$W" && pwd -P)"
trap 'rm -rf "$W"' EXIT

pass() { echo "  PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "  FAIL: $1"; [ $# -lt 2 ] || printf '    %s\n' "$2"; FAIL=$((FAIL+1)); }
assert_rc() { if [ "$3" = "$2" ]; then pass "$1"; else fail "$1" "expected rc=$2, got rc=$3"; fi; }
assert_eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1" "expected '$2', got '$3'"; fi; }
assert_contains() { if grep -qF -- "$2" <<<"$3"; then pass "$1"; else fail "$1" "missing: $2"; fi; }

if ! command -v sqlite3 >/dev/null 2>&1 || ! command -v node >/dev/null 2>&1; then
    echo "skipped: sqlite3 or node not installed"
    echo "luna archive retirement: ok"
    exit 0
fi

export HOME="$W/home" XDG_CACHE_HOME="$W/cache" XDG_CONFIG_HOME="$W/config"
unset QMD_REFRESH_STAMP QMD_REINDEX_STATE INDEX_PATH QMD_CONFIG_DIR QMD_MAINTENANCE_MARKER QMD_INDEX_BINARIES_FILE QMD_EMBED_MODEL QMD_RERANK_MODEL QMD_GENERATE_MODEL QMD_OPENAI_BASE_URL QMD_GATE_REQUIRE_KEY LUNA_HYGIENE_CORPUS
export BUN_INSTALL="$W/bun-none" QMD_REINDEX_KEY_USAGE_CMD=/bin/false
mkdir -p "$HOME" "$XDG_CACHE_HOME/qmd" "$XDG_CONFIG_HOME/qmd" "$W/bin"
MARKER="$W/fence.marker"; : >"$MARKER"
hygiene() { QMD_MAINTENANCE_MARKER="$MARKER" bash "$HYGIENE" "$@"; }

write_cfg() {
    local f="$1" vault="$2" archive="$3"
    {
        printf 'collections:\n  luna:\n    path: %s\n    pattern: "**/*.md"\n' "$vault"
        if [ "$archive" = yes ]; then printf '  luna-archive:\n    path: %s/archive\n    pattern: "**/*.md"\n' "$vault"; fi
        printf '  himmel:\n    path: /srv/himmel\n    pattern: "**/*.md"\nmodels:\n  embed: hf:ggml-org/embeddinggemma-300M-GGUF/embeddinggemma-300M-Q8_0.gguf\n'
    } >"$f"
}

echo "TEST: hygiene on an old config with a registered luna-archive keeps it for the fenced retirement and adds curated luna"
V="$W/vault"; mkdir -p "$V/notes"
CFG="$W/old.yml"; write_cfg "$CFG" "$V" yes
rc=0; hygiene --handover-slug acme/widget --vault "$V" --qmd-config "$CFG" --apply >/dev/null 2>&1 || rc=$?
assert_rc "apply on the old config rc 0" 0 "$rc"
assert_eq "existing archive registration is left for the fenced retirement" 1 "$(grep -c '^  luna-archive:' "$CFG")"
assert_eq "luna is curated" 1 "$(grep -c '^    membership_mode: luna-curated$' "$CFG")"

echo "TEST: hygiene on a config without the archive never re-registers it"
CFG="$W/new.yml"; write_cfg "$CFG" "$V" no
rc=0; hygiene --handover-slug acme/widget --vault "$V" --qmd-config "$CFG" --apply >/dev/null 2>&1 || rc=$?
assert_rc "apply on the new config rc 0" 0 "$rc"
assert_eq "no archive registration after apply" 0 "$(grep -c '^  luna-archive:' "$CFG")"
assert_eq "allow prefix is the adopter slug" 1 "$(grep -c '"handovers/acme/widget/specs/"' "$CFG")"
assert_eq "drafts deny prefix" 1 "$(grep -c '"handovers/acme/widget/specs/drafts/"' "$CFG")"
assert_eq "archive deny prefix" 1 "$(grep -c '"handovers/acme/widget/specs/archive/"' "$CFG")"
cfg_text="$(cat "$CFG")"
assert_eq "no hardcoded owner/repo literal beyond the slug" 0 "$(grep -c 'yotamleo' <<<"${cfg_text//"$W"/}")"
cp "$CFG" "$W/new.once"
rc=0; hygiene --handover-slug acme/widget --vault "$V" --qmd-config "$CFG" --apply >/dev/null 2>&1 || rc=$?
assert_rc "a second apply rc 0" 0 "$rc"
assert_eq "a second apply is a no-op" 0 "$(cmp -s "$CFG" "$W/new.once" && echo 0 || echo 1)"

echo "TEST: curated membership admits exactly the spec and ordinary vault paths"
positive=(
    handovers/acme/widget/specs/designs/a.md handovers/acme/widget/specs/plans/a.md
    handovers/acme/widget/specs/audits/a.md handovers/acme/widget/specs/decisions/a.md
    handovers/acme/widget/specs/plan/a.md handovers/acme/widget/specs/research/a.md
    handovers/acme/widget/specs/design/a.md handovers/acme/widget/specs/audit/a.md
    handovers/acme/widget/specs/standing-rules.md README.md notes/n.md Clippings/c.md
)
negative=(
    handovers/acme/widget/specs/drafts/a.md handovers/acme/widget/specs/archive/a.md
    handovers/acme/widget/status.md handovers/acme/widget/verdicts/v.md
    handovers/other/repo/specs/designs/a.md sessions/s.md sessions/nested/s.md
)
for p in "${positive[@]}" "${negative[@]}"; do mkdir -p "$V/$(dirname "$p")"; : >"$V/$p"; done
out="$(python3 -I "$HELPER" --config "$CFG" luna --scan | sort)"
assert_eq "exact admitted set of the actual files" "$(printf '%s\n' "${positive[@]}" | sort)" "$out"

GATE_SRC="$REPO/scripts/qmd/qmd-jina-gate.mjs"
S="$W/scratch/scripts"; mkdir -p "$S/qmd" "$S/guardrails" "$S/lib"
cp "$GATE_SRC" "$S/qmd/"
cp "$REPO/scripts/lib/salus-model-blocklist.mjs" "$REPO/scripts/lib/salus-blocklist-entry.cjs" "$HELPER" "$S/lib/"
cp "$REPO/scripts/guardrails/egress-matrix-eval.mjs" "$REPO/scripts/guardrails/egress-matrix.json" "$S/guardrails/"
corpus() {
    python3 -I -c '
import json, sys
src, dst, *drop = sys.argv[1:]
data = json.load(open(src))
for name in drop:
    data["collections"].pop(name, None)
json.dump(data, open(dst, "w"))' "$REPO/scripts/qmd/qmd-collection-corpus.json" "$S/qmd/qmd-collection-corpus.json" "$@"
}
REMOTE='openai:qwen/qwen3-embedding-8b'
gate_cfg() {
    local f="$1"; shift
    { echo "collections:"; local c; for c in "$@"; do printf '  %s:\n    path: /nonexistent/%s\n    pattern: "**/*.md"\n' "$c" "$c"; done
      printf 'models:\n  embed: %s\n  openai_base_url: https://openrouter.ai/api/v1\n' "$REMOTE"; } >"$f"
}
DB="$W/phase.sqlite"
gate() { env -u QMD_EMBED_MODEL -u QMD_RERANK_MODEL -u QMD_GENERATE_MODEL node "$S/qmd/qmd-jina-gate.mjs" "$1" "$DB" 2>"$W/gate.err"; }

echo "TEST: phase 0 - archive registered and mapped passes the gate"
sqlite3 "$DB" "CREATE TABLE documents(collection TEXT, active INTEGER); CREATE TABLE store_collections(name TEXT); INSERT INTO documents VALUES('himmel',1),('luna',1),('luna-archive',1),('luna-archive',1),('luna-archive',0); INSERT INTO store_collections VALUES('himmel'),('luna'),('luna-archive');"
gate_cfg "$W/p0.yml" himmel luna luna-archive; corpus
rc=0; gate "$W/p0.yml" || rc=$?
assert_rc "registered and mapped rc 0" 0 "$rc"

echo "TEST: phase A - config no longer lists the archive but active rows remain: refused with the map retained AND with it dropped"
gate_cfg "$W/pa.yml" himmel luna
rc=0; gate "$W/pa.yml" || rc=$?
assert_rc "config removed, map retained, active rows remain rc 3" 3 "$rc"
assert_contains "the active database row alone keeps the gate closed" "exists only in the index database" "$(cat "$W/gate.err")"
corpus luna-archive
rc=0; gate "$W/pa.yml" || rc=$?
assert_rc "config removed, map dropped too early rc 3" 3 "$rc"
assert_contains "refusal names luna-archive" "luna-archive" "$(cat "$W/gate.err")"

echo "TEST: phase B - injected purge failure leaves one active row: still refused, and the map-first rollback (map plus registration) passes again"
sqlite3 "$DB" "UPDATE documents SET active=0 WHERE rowid=(SELECT MIN(rowid) FROM documents WHERE collection='luna-archive' AND active=1);"
assert_eq "one active archive row remains" 1 "$(sqlite3 "$DB" "SELECT COUNT(*) FROM documents WHERE collection='luna-archive' AND active=1;")"
rc=0; gate "$W/pa.yml" || rc=$?
assert_rc "failure with an active row and no map rc 3" 3 "$rc"
corpus
rc=0; gate "$W/p0.yml" || rc=$?
assert_rc "rollback restores the map and registration rc 0" 0 "$rc"

echo "TEST: phase C - active rows purged to zero, then the map without luna-archive passes"
sqlite3 "$DB" "UPDATE documents SET active=0 WHERE collection='luna-archive'; DELETE FROM store_collections WHERE name='luna-archive';"
assert_eq "zero active archive rows" 0 "$(sqlite3 "$DB" "SELECT COUNT(*) FROM documents WHERE collection='luna-archive' AND active=1;")"
corpus luna-archive
rc=0; gate "$W/pa.yml" || rc=$?
assert_rc "purged, map without archive rc 0" 0 "$rc"

echo "TEST: a deliberately unmapped collection refuses the gate rc 3 and the runner rc 10 with no qmd call"
gate_cfg "$W/unmapped.yml" himmel mystery-unmapped
corpus
rc=0; gate "$W/unmapped.yml" || rc=$?
assert_rc "unmapped collection rc 3" 3 "$rc"
assert_contains "names the unmapped collection" "mystery-unmapped" "$(cat "$W/gate.err")"
CALLS="$W/calls"; : >"$CALLS"
printf '#!/bin/sh\necho "$*" >> "%s"\nexit 0\n' "$CALLS" >"$W/bin/qmd"; chmod +x "$W/bin/qmd"
printf '#!/bin/sh\necho curl >> "%s.net"\nexit 0\n' "$CALLS" >"$W/bin/curl"; chmod +x "$W/bin/curl"
cp "$W/unmapped.yml" "$XDG_CONFIG_HOME/qmd/index.yml"
mkdir -p "$HOME/.himmel/state"
printf 'QMD_OPENAI_API_KEY=sk-test-fixture\n' >"$HOME/.himmel/state/qmd-daemon.env"; chmod 600 "$HOME/.himmel/state/qmd-daemon.env"
sqlite3 "$XDG_CACHE_HOME/qmd/index.sqlite" "CREATE TABLE content_vectors(hash TEXT, seq INT, model TEXT); CREATE TABLE documents(collection TEXT, active INTEGER); INSERT INTO documents VALUES('himmel',1),('mystery-unmapped',1);"
rc=0; out=$(PATH="$W/bin:$PATH" bash "$REINDEX" --qmd-bin "$W/bin/qmd" 2>&1) || rc=$?
assert_rc "runner refuses an unmapped collection rc 10" 10 "$rc"
assert_contains "runner names the refusal" "EGRESS REFUSED" "$out"
assert_eq "no qmd call" "" "$(cat "$CALLS")"
assert_eq "no network call" 0 "$([ -e "$CALLS.net" ] && echo 1 || echo 0)"

echo "TEST: the tracked corpus map and egress matrix were not edited by this harness"
if git -C "$REPO" rev-parse --git-dir >/dev/null 2>&1; then
    if git -C "$REPO" diff --quiet -- scripts/qmd/qmd-collection-corpus.json scripts/guardrails/egress-matrix.json; then
        pass "no diff in the tracked corpus map or matrix"
    else
        fail "tracked corpus map or matrix changed"
    fi
else
    pass "not a git checkout: tracked-file diff check skipped"
fi

echo
echo "test summary: $PASS passed, $FAIL failed"
if [ "$FAIL" -eq 0 ]; then echo "luna archive retirement: ok"; exit 0; fi
exit 1
