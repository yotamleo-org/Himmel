#!/usr/bin/env bash
# Promise: the named gmail and salus indexes refresh on local models only, stamp only a verified tiered-complete embed, keep their own state files, refuse a maintenance window and any remote model before a provider call, and leave the egress matrix unchanged.
# Platform guard (posix-bash): POSIX bash 3.2+.
# test-gmail-qmd-tiering.sh - acceptance harness (B2 plan I6) over qmd-reindex.sh and qmd-jina-gate.mjs with a mock qmd and a mock curl.
set -uo pipefail
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
REINDEX="$REPO/scripts/luna/qmd-reindex.sh"
GATE="$REPO/scripts/qmd/qmd-jina-gate.mjs"
PASS=0; FAIL=0
W="$(mktemp -d -t gmail-qmd-tiering.XXXXXX)" || exit 1
W="$(cd "$W" && pwd -P)"
trap 'rm -rf "$W"' EXIT

pass() { echo "  PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "  FAIL: $1"; [ $# -lt 2 ] || printf '    %s\n' "$2"; FAIL=$((FAIL+1)); }
assert_rc() { if [ "$3" = "$2" ]; then pass "$1"; else fail "$1" "expected rc=$2, got rc=$3"; fi; }
assert_eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1" "expected '$2', got '$3'"; fi; }
assert_contains() { if grep -qF -- "$2" <<<"$3"; then pass "$1"; else fail "$1" "missing: $2"; fi; }

if ! command -v node >/dev/null 2>&1; then
    echo "skipped: node not installed"
    exit 0
fi

export HOME="$W/home" XDG_CACHE_HOME="$W/cache" XDG_CONFIG_HOME="$W/config"
unset QMD_REFRESH_STAMP QMD_REINDEX_STATE INDEX_PATH QMD_CONFIG_DIR QMD_MAINTENANCE_MARKER QMD_INDEX_BINARIES_FILE QMD_EMBED_MODEL QMD_RERANK_MODEL QMD_GENERATE_MODEL QMD_OPENAI_BASE_URL QMD_GATE_REQUIRE_KEY QMD_OPENAI_API_KEY
export BUN_INSTALL="$W/bun-none" QMD_REINDEX_KEY_USAGE_CMD=/bin/false
CACHE="$XDG_CACHE_HOME/qmd"; CFG="$XDG_CONFIG_HOME/qmd"
mkdir -p "$HOME" "$CACHE" "$CFG" "$W/bin"
CALLS="$W/qmd.calls"; NET="$W/net.calls"; MODE="$W/mode"

cat >"$W/bin/qmd" <<MOCK
#!/bin/sh
echo "\$*" >> "$CALLS"
[ "\${1:-}" != --index ] || shift 2
case "\${1:-}" in
    embed)
        case "\$(cat "$MODE" 2>/dev/null)" in
            tiered) echo "All eligible content hashes already have embeddings." ;;
            zero) echo "0 eligible hashes need vectors" ;;
            pending) echo "12 eligible hashes need vectors" ;;
            working) echo "Embedded 100 chunks from 20 documents in 5s" ;;
            *) echo "All content hashes already have embeddings." ;;
        esac ;;
    cleanup) echo "Cleaned up 0 orphaned embedding chunks" ;;
    *) echo "Indexed: 0 new, 0 updated, 5 unchanged, 0 removed" ;;
esac
exit 0
MOCK
printf '#!/bin/sh\necho "curl $*" >> "%s"\nexit 0\n' "$NET" >"$W/bin/curl"
chmod +x "$W/bin/qmd" "$W/bin/curl"
export PATH="$W/bin:$PATH"

LOCAL_E='hf:Qwen/Qwen3-Embedding-0.6B-GGUF/Qwen3-Embedding-0.6B-Q8_0.gguf'
LOCAL_R='hf:ggml-org/Qwen3-Reranker-0.6B-Q8_0-GGUF/qwen3-reranker-0.6b-q8_0.gguf'
LOCAL_G='hf:tobil/qmd-query-expansion-1.7B-gguf/qmd-query-expansion-1.7B-q4_k_m.gguf'
write_cfg() {
    local name="$1" embed="$2" rerank="$3" gen="$4"
    printf 'collections:\n  %s:\n    path: %s/%s-notes\n    pattern: "**/*.md"\nmodels:\n  embed: %s\n  rerank: %s\n  generate: %s\n  openai_base_url: https://openrouter.ai/api/v1\n' \
        "$name" "$W" "$name" "$embed" "$rerank" "$gen" >"$CFG/$name.yml"
}
reset() { : >"$CALLS"; rm -f "$NET" "$MODE"; rm -f "$CACHE"/gmail.* "$CACHE"/salus.* "$CACHE"/.maintenance.* "$CACHE"/refresh-stamp "$CACHE"/reindex-state; }
calls() { cat "$CALLS" 2>/dev/null || true; }
net() { cat "$NET" 2>/dev/null || true; }  # read-sink-ok: scratch file under this harness's own mktemp root
files() { local f; for f in "$CACHE"/* "$CACHE"/.[!.]*; do [ ! -e "$f" ] || printf '%s ' "$f"; done; }

write_cfg gmail "$LOCAL_E" "$LOCAL_R" "$LOCAL_G"
write_cfg salus "$LOCAL_E" "$LOCAL_R" "$LOCAL_G"

echo "TEST: local effective models for all three roles pass the gate and the runner makes no provider call"
for ix in gmail salus; do
    rc=0; node "$GATE" "$CFG/$ix.yml" "$CACHE/$ix.sqlite" >/dev/null 2>&1 || rc=$?
    assert_rc "$ix local models gate rc 0" 0 "$rc"
    reset; printf 'tiered' >"$MODE"
    rc=0; bash "$REINDEX" --index "$ix" >/dev/null 2>&1 || rc=$?
    assert_rc "$ix refresh rc 0" 0 "$rc"
    assert_eq "$ix made no network call" "" "$(net)"
done

echo "TEST: gmail keeps its own stamp and state apart from the default index"
reset; printf 'tiered' >"$MODE"
printf 'default-stamp\n' >"$CACHE/refresh-stamp"; printf 'default-state\n' >"$CACHE/reindex-state"
rc=0; bash "$REINDEX" --index gmail >/dev/null 2>&1 || rc=$?
assert_rc "gmail refresh rc 0" 0 "$rc"
assert_contains "gmail stamp exists" "gmail.refresh-stamp" "$(files)"
assert_contains "gmail state exists" "gmail.reindex-state" "$(files)"
assert_eq "default stamp untouched" "default-stamp" "$(cat "$CACHE/refresh-stamp")"
assert_eq "default state untouched" "default-state" "$(cat "$CACHE/reindex-state")"
assert_contains "gmail state records rc 0" "rc=0" "$(cat "$CACHE/gmail.reindex-state")"
assert_eq "every call names the gmail index" 0 "$(calls | grep -vc -- '--index gmail')"
assert_contains "the embed call names the gmail index" "--index gmail embed" "$(calls)"

echo "TEST: tiered completeness sentinels write the stamp; pending eligible hashes do not"
for m in tiered zero; do
    reset; printf '%s' "$m" >"$MODE"
    rc=0; bash "$REINDEX" --index gmail >/dev/null 2>&1 || rc=$?
    assert_rc "$m sentinel rc 0" 0 "$rc"
    assert_contains "$m sentinel stamps" "gmail.refresh-stamp" "$(files)"
done
reset; printf 'pending' >"$MODE"
rc=0; bash "$REINDEX" --index gmail >/dev/null 2>&1 || rc=$?
assert_rc "pending eligible hashes rc 5" 5 "$rc"
assert_eq "pending eligible hashes write no stamp" no "$([ -e "$CACHE/gmail.refresh-stamp" ] && echo yes || echo no)"
assert_contains "pending state records rc 5" "rc=5" "$(cat "$CACHE/gmail.reindex-state")"
reset; printf 'working' >"$MODE"
rc=0; QMD_REINDEX_EMBED_MAX_SESSIONS=2 bash "$REINDEX" --index gmail >/dev/null 2>&1 || rc=$?
assert_rc "embed that never completes rc 5" 5 "$rc"
assert_eq "no stamp after an incomplete embed" no "$([ -e "$CACHE/gmail.refresh-stamp" ] && echo yes || echo no)"
reset; printf 'garbled' >"$MODE"
printf '#!/bin/sh\necho "qmd reworded its output"\n' >"$W/bin/qmd-reword"; chmod +x "$W/bin/qmd-reword"
rc=0; bash "$REINDEX" --index gmail --qmd-bin "$W/bin/qmd-reword" >/dev/null 2>&1 || rc=$?
assert_rc "an unreadable verifier rc 6" 6 "$rc"
assert_eq "an unreadable verifier writes no stamp" no "$([ -e "$CACHE/gmail.refresh-stamp" ] && echo yes || echo no)"

echo "TEST: a maintenance marker refuses rc 10 and keeps the existing gmail stamp"
reset; printf 'tiered' >"$MODE"
printf 'old-stamp\n' >"$CACHE/gmail.refresh-stamp"; : >"$CACHE/.maintenance.lock.marker"
rc=0; bash "$REINDEX" --index gmail >/dev/null 2>&1 || rc=$?
assert_rc "maintenance rc 10" 10 "$rc"
assert_eq "no qmd call during maintenance" "" "$(calls)"
assert_eq "existing stamp kept" "old-stamp" "$(cat "$CACHE/gmail.refresh-stamp")"
rm -f "$CACHE/.maintenance.lock.marker"

echo "TEST: a remote model for gmail or salus is refused before any qmd or provider call"
for ix in gmail salus; do
    for role in embed rerank generate; do
        reset
        write_cfg "$ix" "$LOCAL_E" "$LOCAL_R" "$LOCAL_G"
        case "$role" in
            embed) write_cfg "$ix" 'openai:qwen/qwen3-embedding-8b' "$LOCAL_R" "$LOCAL_G" ;;
            rerank) write_cfg "$ix" "$LOCAL_E" 'openai:cohere/rerank-4-fast' "$LOCAL_G" ;;
            generate) write_cfg "$ix" "$LOCAL_E" "$LOCAL_R" 'openai:google/gemini-2.5-flash-lite' ;;
        esac
        rc=0; node "$GATE" "$CFG/$ix.yml" "$CACHE/$ix.sqlite" >/dev/null 2>&1 || rc=$?
        assert_rc "$ix $role in the config: gate rc 3" 3 "$rc"
        rc=0; bash "$REINDEX" --index "$ix" >/dev/null 2>&1 || rc=$?
        assert_rc "$ix $role in the config: runner rc 10" 10 "$rc"
        assert_eq "$ix $role in the config: no qmd call" "" "$(calls)"
        assert_eq "$ix $role in the config: no provider call" "" "$(net)"
    done
    write_cfg "$ix" "$LOCAL_E" "$LOCAL_R" "$LOCAL_G"
    for var in QMD_EMBED_MODEL QMD_RERANK_MODEL QMD_GENERATE_MODEL; do
        reset
        rc=0; env "$var=openai:qwen/qwen3-embedding-8b" QMD_OPENAI_BASE_URL=https://openrouter.ai/api/v1 node "$GATE" "$CFG/$ix.yml" "$CACHE/$ix.sqlite" >/dev/null 2>&1 || rc=$?
        assert_rc "$ix $var: gate rc 3" 3 "$rc"
        rc=0; env "$var=openai:qwen/qwen3-embedding-8b" QMD_OPENAI_BASE_URL=https://openrouter.ai/api/v1 bash "$REINDEX" --index "$ix" >/dev/null 2>&1 || rc=$?
        assert_rc "$ix $var: runner rc 10" 10 "$rc"
        assert_eq "$ix $var: no qmd call" "" "$(calls)"
        assert_eq "$ix $var: no provider call" "" "$(net)"
    done
done

echo "TEST: the egress matrix and corpus map are unchanged"
if git -C "$REPO" rev-parse --git-dir >/dev/null 2>&1; then
    if git -C "$REPO" diff --quiet -- scripts/guardrails/egress-matrix.json scripts/qmd/qmd-collection-corpus.json; then
        pass "no diff in egress-matrix.json or qmd-collection-corpus.json"
    else
        fail "egress-matrix.json or qmd-collection-corpus.json changed"
    fi
else
    pass "not a git checkout: tracked-file diff check skipped"
fi
assert_contains "gmail stays mapped to its own corpus" '"gmail": ["gmail"]' "$(cat "$REPO/scripts/qmd/qmd-collection-corpus.json")"

echo
echo "test summary: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
