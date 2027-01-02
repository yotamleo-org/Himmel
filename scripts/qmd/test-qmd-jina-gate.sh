#!/usr/bin/env bash
# test-qmd-jina-gate.sh - an index holding a collection the egress matrix denies for a remote service must never run a model there.
# Covers qmd-jina-gate.mjs and the daemon launcher that calls it. Hermetic: temp HOME, mock qmd and curl.
set -u

repo_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
gate="$repo_root/scripts/qmd/qmd-jina-gate.mjs"
ensure="$repo_root/marketplace/plugins/qmd/scripts/ensure-qmd-daemon.sh" # t13b-ok: path of the ensure script under test
fail() { echo "FAIL: $1" >&2; exit 1; }

work="$(mktemp -d "${TMPDIR:-/tmp}/qmd-jina-gate.XXXXXX")" || exit 1
trap 'rm -rf "$work"' EXIT

REMOTE_EMBED='openai:qwen/qwen3-embedding-8b'
REMOTE_RERANK='openai:cohere/rerank-4-fast'
LOCAL_EMBED='hf:Qwen/Qwen3-Embedding-0.6B-GGUF/Qwen3-Embedding-0.6B-Q8_0.gguf'

cfg() {
  local f="$1" embed="$2" rerank="$3" base="$4"; shift 4
  {
    echo "collections:"
    local c
    for c in "$@"; do printf '  %s:\n    path: /nonexistent/%s\n    pattern: "**/*.md"\n' "$c" "$c"; done
    echo "models:"
    echo "  embed: $embed"
    echo "  rerank: $rerank"
    if [ "$base" != "-" ]; then echo "  openai_base_url: $base"; fi
  } > "$f"
}

run_gate() { env -u QMD_EMBED_MODEL -u QMD_RERANK_MODEL -u QMD_GENERATE_MODEL -u QMD_OPENAI_BASE_URL node "$gate" "$@" 2>"$work/err"; }

cfg "$work/a.yml" "$REMOTE_EMBED" "$LOCAL_EMBED" https://openrouter.ai/api/v1 himmel luna salus
run_gate "$work/a.yml"; rc=$?
[ "$rc" -eq 3 ] || fail "(1) salus in a remote-embed index: expected rc 3, got $rc"
grep -q 'salus' "$work/err" || fail "(1) the refusal must name salus: $(cat "$work/err")"

cfg "$work/b.yml" "$LOCAL_EMBED" "$REMOTE_RERANK" https://openrouter.ai/api/v1 himmel salus
run_gate "$work/b.yml"; rc=$?
[ "$rc" -eq 3 ] || fail "(2) salus in a remote-rerank index: expected rc 3, got $rc"

cfg "$work/c.yml" "$REMOTE_EMBED" "$REMOTE_RERANK" https://openrouter.ai/api/v1 \
  himmel luna ggs-local ggs-bridge agent-command-chain station-ops nvidia-steam-shader-cache jira-himmel roadmap-plan skills
run_gate "$work/c.yml"; rc=$?
[ "$rc" -eq 0 ] || fail "(3) the non-salus index on OpenRouter: expected rc 0, got $rc: $(cat "$work/err")"

cfg "$work/d.yml" "$LOCAL_EMBED" "hf:ggml-org/Qwen3-Reranker-0.6B-Q8_0-GGUF/qwen3-reranker-0.6b-q8_0.gguf" - salus
run_gate "$work/d.yml"; rc=$?
[ "$rc" -eq 0 ] || fail "(4) local salus index: expected rc 0, got $rc: $(cat "$work/err")"

cfg "$work/e.yml" "$REMOTE_EMBED" "$LOCAL_EMBED" https://openrouter.ai/api/v1 himmel mystery-collection
run_gate "$work/e.yml"; rc=$?
[ "$rc" -eq 3 ] || fail "(5) unmapped collection on OpenRouter: expected rc 3, got $rc"
grep -q 'mystery-collection' "$work/err" || fail "(5) the refusal must name the unmapped collection"

cfg "$work/f.yml" "$LOCAL_EMBED" "$LOCAL_EMBED" - salus
QMD_EMBED_MODEL="$REMOTE_EMBED" QMD_OPENAI_BASE_URL=https://openrouter.ai/api/v1 node "$gate" "$work/f.yml" 2>"$work/err"; rc=$?
[ "$rc" -eq 3 ] || fail "(6) QMD_EMBED_MODEL=openai:... on a salus index: expected rc 3, got $rc"

cfg "$work/g.yml" "openai:local-embed" "$LOCAL_EMBED" http://127.0.0.1:8080/v1 salus
run_gate "$work/g.yml"; rc=$?
[ "$rc" -eq 0 ] || fail "(7) loopback endpoint on salus: expected rc 0, got $rc: $(cat "$work/err")"

cfg "$work/h.yml" "$REMOTE_EMBED" "$LOCAL_EMBED" - himmel salus
run_gate "$work/h.yml"; rc=$?
[ "$rc" -eq 3 ] || fail "(8) openai: model with no base url on a salus index: expected rc 3, got $rc"

cfg "$work/i.yml" "$LOCAL_EMBED" "$LOCAL_EMBED" https://openrouter.ai/api/v1 himmel
printf '  generate: openai:other-model\n' >> "$work/i.yml"
run_gate "$work/i.yml"; rc=$?
[ "$rc" -eq 3 ] || fail "(9) remote generate role: expected rc 3, got $rc"

run_gate "$work/does-not-exist.yml"; rc=$?
[ "$rc" -eq 2 ] || fail "(10) missing config: expected rc 2, got $rc"

printf 'collections:\n  salus:\n    path: /x\nmodels: {embed: "openai:qwen/qwen3-embedding-8b", openai_base_url: "https://openrouter.ai/api/v1"}\n' > "$work/j.yml"
run_gate "$work/j.yml"; rc=$?
[ "$rc" -eq 3 ] || fail "(10a) flow-style models with salus: expected rc 3, got $rc"

printf 'collections:\n    himmel:\n        path: /x\n    salus:\n        path: /y\nmodels:\n    embed: openai:qwen/qwen3-embedding-8b\n    openai_base_url: https://openrouter.ai/api/v1\n' > "$work/k.yml"
run_gate "$work/k.yml"; rc=$?
[ "$rc" -eq 3 ] || fail "(10b) four-space indentation with salus: expected rc 3, got $rc"
grep -q 'salus' "$work/err" || fail "(10b) the refusal must name salus"

printf 'collections: {salus: {path: /x}}\nmodels:\n  embed: openai:qwen/qwen3-embedding-8b\n  openai_base_url: https://openrouter.ai/api/v1\n' > "$work/l.yml"
run_gate "$work/l.yml"; rc=$?
[ "$rc" -eq 3 ] || fail "(10c) flow-style collections: expected rc 3, got $rc"

printf 'collections:\n  salus:\n    path: /x\nmodels:\n  embed: "openai\\x3aqwen/qwen3-embedding-8b"\n  openai_base_url: https://openrouter.ai/api/v1\n' > "$work/m.yml"
run_gate "$work/m.yml"; rc=$?
[ "$rc" -eq 3 ] || fail "(10d) escaped openai URI with salus: expected rc 3, got $rc"

printf 'collections:\n  salus:\n    path: /x\nmodels:\n  "embed": "openai\\x3aqwen/qwen3-embedding-8b"\n  openai_base_url: https://openrouter.ai/api/v1\n' > "$work/n.yml"
run_gate "$work/n.yml"; rc=$?
[ "$rc" -eq 3 ] || fail "(10e) quoted role key with escaped URI: expected rc 3, got $rc"

printf 'collections:\n  luna:\n    path: /x\nmodels:\n  - embed: openai:qwen/qwen3-embedding-8b\n' > "$work/o.yml"
run_gate "$work/o.yml"; rc=$?
[ "$rc" -eq 3 ] || fail "(10f) unparsed models entry: expected rc 3, got $rc"

printf 'collections:\n  salus:\n    path: /x\nmodels:\n  openai_base_url: https://openrouter.ai/api/v1\n' > "$work/p.yml"
QMD_EMBED_MODEL=openai:remote-model.gguf node "$gate" "$work/p.yml" 2>"$work/err"; rc=$?
[ "$rc" -eq 3 ] || fail "(10g) openai:...gguf with salus: expected rc 3, got $rc"

printf 'collections:\n  luna:\n    path: /x\nmodels:\n  embed: openai:qwen/qwen3-embedding-8b\n  openai_base_url: http://openrouter.ai/api/v1\n' > "$work/q.yml"
run_gate "$work/q.yml"; rc=$?
[ "$rc" -eq 3 ] || fail "(10h) http endpoint: expected rc 3, got $rc"

printf 'collections:\n  salus:\n    path: /x\n"models":\n  embed: "openai\\x3aqwen/qwen3-embedding-8b"\n  openai_base_url: https://openrouter.ai/api/v1\n' > "$work/qk.yml"
run_gate "$work/qk.yml"; rc=$?
[ "$rc" -eq 3 ] || fail "(10i) quoted top-level models key with salus: expected rc 3, got $rc"

printf 'collections:\n  himmel:\n    path: /x\nmodels:\n  embed: openai:qwen/qwen3-embedding-8b\n  openai_base_url: http://openrouter.ai/api/v1\n' > "$work/qh.yml"
run_gate "$work/qh.yml"; rc=$?
[ "$rc" -eq 3 ] || fail "(10j) http endpoint on a himmel-only index: expected rc 3, got $rc"

printf 'collections:\n  salus:\n    path: /x\nmodels: {embed: "openai\\x3aqwen/qwen3-embedding-8b", openai_base_url: "https://openrouter.ai/api/v1"}\n' > "$work/fe.yml"
run_gate "$work/fe.yml"; rc=$?
[ "$rc" -eq 3 ] || fail "(10k) flow-style models with an escaped URI and salus: expected rc 3, got $rc"

for empty in 'null' '{}' 'null # none'; do
  printf 'collections:\n  himmel:\n    path: /x\nmodels: %s\n' "$empty" > "$work/em.yml"
  run_gate "$work/em.yml"; rc=$?
  [ "$rc" -eq 0 ] || fail "(10l) models: $empty over a salus-free config: expected rc 0, got $rc: $(cat "$work/err")"
done
for inl in '{embed: openai:qwen/qwen3-embedding-8b}' 'nullx' '[]'; do
  printf 'collections:\n  himmel:\n    path: /x\nmodels: %s\n' "$inl" > "$work/em.yml"
  run_gate "$work/em.yml"; rc=$?
  [ "$rc" -eq 3 ] || fail "(10l) models: $inl must stay refused: expected rc 3, got $rc"
done
printf 'collections:\n  salus:\n    path: /x\nmodels:\n  embed: openai:qwen/qwen3-embedding-8b\n  openai_base_url: https://openrouter.ai/api/v1\n' > "$work/em.yml"
run_gate "$work/em.yml"; rc=$?
[ "$rc" -eq 3 ] || fail "(10l) plain remote models block with salus: expected rc 3, got $rc"
printf 'collections:\n  salus:\n    path: /x\nmodels:\n  embed: %s\n  rerank: %s\n' "$LOCAL_EMBED" "$LOCAL_EMBED" > "$work/em.yml"
run_gate "$work/em.yml"; rc=$?
[ "$rc" -eq 0 ] || fail "(10l) local hf: models with salus: expected rc 0, got $rc: $(cat "$work/err")"
printf 'collections:\n  salus:\n    path: /x\nmodels:\n  embed: /m/e.gguf\n  rerank: /m/r.gguf\n' > "$work/em.yml"
run_gate "$work/em.yml"; rc=$?
[ "$rc" -eq 0 ] || fail "(10l) local .gguf models with salus: expected rc 0, got $rc: $(cat "$work/err")"

for key in '"mo\x64els"' '"\x6dodels"' "'mod\\x65ls'" '"coll\x65ctions"'; do
  printf 'collections:\n  salus:\n    path: /x\n%s:\n  embed: "openai\\x3aqwen/qwen3-embedding-8b"\n  openai_base_url: https://openrouter.ai/api/v1\n' "$key" > "$work/ek.yml"
  run_gate "$work/ek.yml"; rc=$?
  [ "$rc" -eq 3 ] || fail "(10m) escaped top-level key $key: expected rc 3, got $rc"
  grep -q 'escaped quoted top-level key' "$work/err" || fail "(10m) $key: the refusal must carry the escaped-key message: $(cat "$work/err")"
done
printf 'collections:\n  himmel:\n    path: /x\n"mo\\x64els":\n  embed: %s\n' "$LOCAL_EMBED" > "$work/ek.yml"
run_gate "$work/ek.yml"; rc=$?
[ "$rc" -eq 3 ] || fail "(10m) escaped key over local models: expected rc 3, got $rc"

for key in 'models :' '? models' '&a models:' '!!str models:'; do
  printf 'collections:\n  himmel:\n    path: /x\n%s\n  embed: "openai\\x3aqwen/qwen3-embedding-8b"\n  openai_base_url: https://openrouter.ai/api/v1\n' "$key" > "$work/ak.yml"
  run_gate "$work/ak.yml"; rc=$?
  [ "$rc" -eq 3 ] || fail "(10n) top-level key '$key': expected rc 3, got $rc"
  grep -q 'unrecognised top-level key syntax' "$work/err" || fail "(10n) '$key': the refusal must carry the unrecognised-syntax message: $(cat "$work/err")"
done

printf 'collections:\r\n  himmel:\r\n    path: /x\r\nmodels: # c\r\n  embed: "openai\\x3aqwen/qwen3-embedding-8b"\r\n  openai_base_url: https://openrouter.ai/api/v1\r\n' > "$work/sh.yml"
run_gate "$work/sh.yml"; rc=$?
[ "$rc" -eq 3 ] || fail "(10o) CRLF models block with a trailing comment: expected rc 3, got $rc"
printf '\357\273\277models:\n  embed: "openai\\x3aqwen/qwen3-embedding-8b"\n  openai_base_url: https://openrouter.ai/api/v1\ncollections:\n  himmel:\n    path: /x\n' > "$work/sh.yml"
run_gate "$work/sh.yml"; rc=$?
[ "$rc" -eq 3 ] || fail "(10o) BOM before a models block: expected rc 3, got $rc"
printf '  collections:\n    himmel:\n      path: /x\n  models:\n    embed: "openai\\x3aqwen/qwen3-embedding-8b"\n    openai_base_url: https://openrouter.ai/api/v1\n' > "$work/sh.yml"
run_gate "$work/sh.yml"; rc=$?
[ "$rc" -eq 3 ] || fail "(10o) indented root mapping: expected rc 3, got $rc"
for esc in 'openai\x3aother' 'openai:other' 'openai\U0000003aother'; do
  printf 'collections:\n  himmel:\n    path: /x\nextra:\n  x: "%s"\n' "$esc" > "$work/sh.yml"
  run_gate "$work/sh.yml"; rc=$?
  [ "$rc" -eq 3 ] || fail "(10o) escaped colon $esc outside a role: expected rc 3, got $rc"
done
printf '# qmd config\r\n\r\ncollections:\r\n  himmel:\r\n    path: /x # note\r\n\r\nmodels:\r\n  embed: %s\r\n' "$LOCAL_EMBED" > "$work/sh.yml"
run_gate "$work/sh.yml"; rc=$?
[ "$rc" -eq 0 ] || fail "(10o) ordinary CRLF config with comments and blank lines: expected rc 0, got $rc: $(cat "$work/err")"

OR_EMBED='openai:qwen/qwen3-embedding-8b'
OR_RERANK='openai:cohere/rerank-4-fast'
OR_GENERATE='openai:google/gemini-2.5-flash-lite'
OR_BASE=https://openrouter.ai/api/v1

cfg "$work/or1.yml" "$OR_EMBED" "$OR_RERANK" "$OR_BASE" \
  himmel luna ggs-local ggs-bridge agent-command-chain station-ops nvidia-steam-shader-cache jira-himmel roadmap-plan skills
run_gate "$work/or1.yml"; rc=$?
[ "$rc" -eq 0 ] || fail "(22) non-salus index on pinned OpenRouter models: expected rc 0, got $rc: $(cat "$work/err")"

cfg "$work/or2.yml" "$OR_EMBED" "$LOCAL_EMBED" "$OR_BASE" himmel salus
run_gate "$work/or2.yml"; rc=$?
[ "$rc" -eq 3 ] || fail "(23) salus on OpenRouter embed: expected rc 3, got $rc"
grep -q 'salus' "$work/err" || fail "(23) the refusal must name salus: $(cat "$work/err")"
cfg "$work/or3.yml" "$LOCAL_EMBED" "$OR_RERANK" "$OR_BASE" himmel salus
run_gate "$work/or3.yml"; rc=$?
[ "$rc" -eq 3 ] || fail "(23b) salus on OpenRouter rerank: expected rc 3, got $rc"
grep -q 'salus' "$work/err" || fail "(23b) the refusal must name salus"

cfg "$work/or4.yml" 'openai:openai/text-embedding-3-large' "$OR_RERANK" "$OR_BASE" himmel
run_gate "$work/or4.yml"; rc=$?
[ "$rc" -eq 3 ] || fail "(24) unpinned OpenRouter embed model: expected rc 3, got $rc"
grep -q 'pinned' "$work/err" || fail "(24) the refusal must say the model is not pinned: $(cat "$work/err")"
cfg "$work/or5.yml" "$OR_EMBED" 'openai:cohere/rerank-v3.5' "$OR_BASE" himmel
run_gate "$work/or5.yml"; rc=$?
[ "$rc" -eq 3 ] || fail "(24b) unpinned OpenRouter rerank model: expected rc 3, got $rc"
grep -q 'pinned' "$work/err" || fail "(24b) the refusal must say the model is not pinned: $(cat "$work/err")"

cfg "$work/or6.yml" "$OR_RERANK" "$OR_EMBED" "$OR_BASE" himmel
run_gate "$work/or6.yml"; rc=$?
[ "$rc" -eq 3 ] || fail "(25) swapped embed/rerank models: expected rc 3, got $rc"
grep -q 'pinned' "$work/err" || fail "(25) the refusal must say the model is not pinned: $(cat "$work/err")"

cfg "$work/or7.yml" "$OR_EMBED" "$OR_RERANK" "$OR_BASE" himmel
QMD_EMBED_MODEL='openai:openai/text-embedding-3-large' node "$gate" "$work/or7.yml" 2>"$work/err"; rc=$?
[ "$rc" -eq 3 ] || fail "(26) unpinned env model over a pinned file: expected rc 3, got $rc"
grep -q 'pinned' "$work/err" || fail "(26) the refusal must say the model is not pinned: $(cat "$work/err")"

cfg "$work/or8.yml" "$OR_EMBED" "$OR_RERANK" https://openrouter.ai.evil.example/api/v1 himmel
run_gate "$work/or8.yml"; rc=$?
[ "$rc" -eq 3 ] || fail "(27) lookalike OpenRouter host: expected rc 3, got $rc"

cfg "$work/or9.yml" "$OR_EMBED" "$OR_RERANK" "$OR_BASE" himmel
printf '  generate: %s\n' "$OR_GENERATE" >> "$work/or9.yml"
run_gate "$work/or9.yml"; rc=$?
[ "$rc" -eq 0 ] || fail "(28) pinned OpenRouter generate model: expected rc 0, got $rc: $(cat "$work/err")"
cfg "$work/or9b.yml" "$OR_EMBED" "$OR_RERANK" "$OR_BASE" himmel
printf '  generate: openai:qwen/qwen3-embedding-8b\n' >> "$work/or9b.yml"
run_gate "$work/or9b.yml"; rc=$?
[ "$rc" -eq 3 ] || fail "(28b) unpinned OpenRouter generate model: expected rc 3, got $rc"
grep -q 'pinned' "$work/err" || fail "(28b) the refusal must say the model is not pinned: $(cat "$work/err")"
QMD_GENERATE_MODEL='openai:openai/gpt-4o-mini' node "$gate" "$work/or9.yml" 2>"$work/err"; rc=$?
[ "$rc" -eq 3 ] || fail "(28c) unpinned env generate model over a pinned file: expected rc 3, got $rc"
grep -q 'pinned' "$work/err" || fail "(28c) the refusal must say the model is not pinned: $(cat "$work/err")"
cfg "$work/or9c.yml" "$LOCAL_EMBED" "$LOCAL_EMBED" "$OR_BASE" himmel salus
printf '  generate: %s\n' "$OR_GENERATE" >> "$work/or9c.yml"
run_gate "$work/or9c.yml"; rc=$?
[ "$rc" -eq 3 ] || fail "(28d) salus with a pinned OpenRouter generate model: expected rc 3, got $rc"
grep -q 'salus' "$work/err" || fail "(28d) the refusal must name salus: $(cat "$work/err")"
cfg "$work/or9d.yml" "$OR_EMBED" "$OR_RERANK" "$OR_BASE" himmel
printf '  generate: %s\n' "$OR_RERANK" >> "$work/or9d.yml"
run_gate "$work/or9d.yml"; rc=$?
[ "$rc" -eq 3 ] || fail "(28e) rerank model in the generate role: expected rc 3, got $rc"

sqlite3 "$work/db3.sqlite" "CREATE TABLE documents(collection TEXT, active INTEGER); INSERT INTO documents VALUES('himmel',1),('salus',1);"
cfg "$work/or10.yml" "$OR_EMBED" "$OR_RERANK" "$OR_BASE" himmel
run_gate "$work/or10.yml" "$work/db3.sqlite"; rc=$?
[ "$rc" -eq 3 ] || fail "(29) active salus doc under an OpenRouter index: expected rc 3, got $rc"
grep -q 'salus' "$work/err" || fail "(29) the refusal must name salus"

cfg "$work/or11.yml" "$OR_EMBED" "$OR_RERANK" "$OR_BASE" himmel
printf '  openai_api_key: sk-or-not-a-real-key\n' >> "$work/or11.yml"
run_gate "$work/or11.yml"; rc=$?
[ "$rc" -eq 3 ] || fail "(30) api key in index.yml: expected rc 3, got $rc"
grep -q 'api_key' "$work/err" || fail "(30) the refusal must name the key: $(cat "$work/err")"
if grep -q 'not-a-real-key' "$work/err"; then fail "(30) the refusal must not echo the key"; fi
printf 'collections:\n  himmel:\n    path: /nonexistent/himmel\nmodels: {embed: %s, openai_base_url: %s, openai_api_key: sk-flow-secret-1}\n' "$OR_EMBED" "$OR_BASE" > "$work/or12.yml"
run_gate "$work/or12.yml"; rc=$?
[ "$rc" -eq 3 ] || fail "(30b) flow-form api key: expected rc 3, got $rc"
if grep -q 'sk-flow-secret-1' "$work/err"; then fail "(30b) the refusal echoed the flow-form key"; fi
cfg "$work/or13.yml" "$OR_EMBED" "$OR_RERANK" "$OR_BASE" himmel
printf '  "openai_api_key" : sk-spaced-secret-2\n' >> "$work/or13.yml"
run_gate "$work/or13.yml"; rc=$?
[ "$rc" -eq 3 ] || fail "(30c) spaced-colon api key: expected rc 3, got $rc"
if grep -q 'sk-spaced-secret-2' "$work/err"; then fail "(30c) the refusal echoed the spaced-colon key"; fi

mkdir -p "$work/vault/salus/sub" "$work/vault/other" "$work/marked/sub" "$work/glm" "$work/qc" "$work/vault2/s"
printf '%s\n' "$work/vault/salus" > "$work/glm/phi-roots"
: > "$work/marked/.salus"
pcfg() {
  printf 'collections:\n  %s:\n    path: %s\n    pattern: "**/*.md"\nmodels:\n  embed: %s\n  rerank: %s\n  openai_base_url: %s\n' "$2" "$3" "$OR_EMBED" "$OR_RERANK" "$OR_BASE" > "$1"
}
run_path() { env -u QMD_EMBED_MODEL -u QMD_RERANK_MODEL -u QMD_GENERATE_MODEL -u QMD_OPENAI_BASE_URL CLAUDE_GLM_CONFIG_DIR="$work/glm" QMD_CONFIG_DIR="$work/qc" node "$gate" "$@" 2>"$work/err"; }
pcfg "$work/p1.yml" himmel "$work/vault/salus"
run_path "$work/p1.yml"; rc=$?
[ "$rc" -eq 3 ] || fail "(31a) himmel pointing at the salus root: expected rc 3, got $rc"
grep -q 'PHI root' "$work/err" || fail "(31a) the refusal must name the PHI root: $(cat "$work/err")"
pcfg "$work/p2.yml" luna "$work/vault"
run_path "$work/p2.yml"; rc=$?
[ "$rc" -eq 3 ] || fail "(31b) luna pointing at a directory that contains the salus root: expected rc 3, got $rc"
pcfg "$work/p3.yml" himmel "$work/vault/salus/sub"
run_path "$work/p3.yml"; rc=$?
[ "$rc" -eq 3 ] || fail "(31c) himmel pointing inside the salus root: expected rc 3, got $rc"
pcfg "$work/p4.yml" himmel "$work/vault/other"
run_path "$work/p4.yml"; rc=$?
[ "$rc" -eq 0 ] || fail "(31d) himmel on a path clear of every PHI root: expected rc 0, got $rc: $(cat "$work/err")"
pcfg "$work/p5.yml" himmel "$work/marked/sub"
run_path "$work/p5.yml"; rc=$?
[ "$rc" -eq 3 ] || fail "(31e) himmel inside a .salus vault: expected rc 3, got $rc"
printf 'collections:\n  salus:\n    path: %s\n' "$work/vault2/s" > "$work/qc/salus.yml"
pcfg "$work/p6.yml" himmel "$work/vault2/s"
env CLAUDE_GLM_CONFIG_DIR="$work/none" QMD_CONFIG_DIR="$work/qc" node "$gate" "$work/p6.yml" 2>"$work/err"; rc=$?
[ "$rc" -eq 3 ] || fail "(31f) himmel on the path the sibling salus config declares: expected rc 3, got $rc"
rm -f "$work/qc/salus.yml"
if [ "$(id -u)" -ne 0 ]; then
  chmod 000 "$work/glm/phi-roots"
  run_path "$work/p4.yml"; rc=$?
  chmod 600 "$work/glm/phi-roots"
  [ "$rc" -eq 3 ] || fail "(31g) an unreadable PHI root list must fail closed: expected rc 3, got $rc"
fi
printf 'collections:\n  himmel:\n    pattern: "**/*.md"\nmodels:\n  embed: %s\n  openai_base_url: %s\n' "$OR_EMBED" "$OR_BASE" > "$work/p7.yml"
run_path "$work/p7.yml"; rc=$?
[ "$rc" -eq 3 ] || fail "(31h) a collection with no path cannot be checked: expected rc 3, got $rc"

ln -s "$work/marked" "$work/link-to-marked"
pcfg "$work/p8.yml" himmel "$work/link-to-marked/sub"
run_path "$work/p8.yml"; rc=$?
[ "$rc" -eq 3 ] || fail "(31i) himmel behind a symlink into a .salus vault: expected rc 3, got $rc"
mkdir -p "$work/sib2" "$work/vault3/s"
printf 'collections:\n  salus:\n    path: %s\n' "$work/vault3/s" > "$work/sib2/salus.yml"
pcfg "$work/sib2/p9.yml" himmel "$work/vault3/s"
env CLAUDE_GLM_CONFIG_DIR="$work/none" QMD_CONFIG_DIR="$work/none" node "$gate" "$work/sib2/p9.yml" 2>"$work/err"; rc=$?
[ "$rc" -eq 3 ] || fail "(31j) a salus config next to the checked config, outside QMD_CONFIG_DIR: expected rc 3, got $rc"
if [ "$(id -u)" -ne 0 ]; then
  mkdir -p "$work/unreadable"
  chmod 000 "$work/unreadable"
  env CLAUDE_GLM_CONFIG_DIR="$work/none" QMD_CONFIG_DIR="$work/unreadable" node "$gate" "$work/p4.yml" 2>"$work/err"; rc=$?
  chmod 700 "$work/unreadable"
  [ "$rc" -eq 3 ] || fail "(31k) an unlistable sibling config directory must fail closed: expected rc 3, got $rc"
fi

cfg "$work/u1.yml" "openai:unpinned-model" "$LOCAL_EMBED" - himmel
run_gate "$work/u1.yml"; rc=$?
[ "$rc" -eq 3 ] || fail "(32a) remote model with no base URL: expected rc 3, got $rc"
cfg "$work/u2.yml" "openai:unpinned-model" "$LOCAL_EMBED" "not a url" himmel
run_gate "$work/u2.yml"; rc=$?
[ "$rc" -eq 3 ] || fail "(32b) remote model with an unparseable base URL: expected rc 3, got $rc"

ln -s "$work/marked/sub" "$work/link-direct"
pcfg "$work/p10.yml" himmel "$work/link-direct"
run_path "$work/p10.yml"; rc=$?
[ "$rc" -eq 3 ] || fail "(33) a symlink straight onto a path inside a .salus vault: expected rc 3, got $rc"
grep -q '.salus vault' "$work/err" || fail "(33) the refusal must name the .salus vault: $(cat "$work/err")"

mkdir -p "$work/above/deep/er/vault" "$work/clean/deep/er"
: > "$work/above/deep/er/vault/.salus"
pcfg "$work/p11.yml" luna "$work/above"
run_path "$work/p11.yml"; rc=$?
[ "$rc" -eq 3 ] || fail "(34a) a collection containing a .salus vault below it: expected rc 3, got $rc"
grep -q 'contains a .salus vault' "$work/err" || fail "(34a) the refusal must say the vault is below: $(cat "$work/err")"
pcfg "$work/p12.yml" luna "$work/clean"
run_path "$work/p12.yml"; rc=$?
[ "$rc" -eq 0 ] || fail "(34b) a clean tree must pass the downward check: rc $rc: $(cat "$work/err")"
if [ "$(id -u)" -ne 0 ]; then
  mkdir -p "$work/locked-tree/sub/hidden"
  chmod 000 "$work/locked-tree/sub"
  pcfg "$work/p13.yml" luna "$work/locked-tree"
  run_path "$work/p13.yml"; rc=$?
  chmod 755 "$work/locked-tree/sub"
  [ "$rc" -eq 3 ] || fail "(34d) an unreadable sub-directory under a remote collection: expected rc 3, got $rc"
  mkdir -p "$work/glm-locked"
  chmod 000 "$work/glm-locked"
  CLAUDE_GLM_CONFIG_DIR="$work/glm-locked" QMD_CONFIG_DIR="$work/qc" node "$gate" "$work/p4.yml" 2>"$work/err"; rc=$?
  chmod 700 "$work/glm-locked"
  [ "$rc" -eq 3 ] || fail "(34c) an unreadable claude-glm config dir must fail closed: expected rc 3, got $rc"
  grep -q 'claude-glm' "$work/err" || fail "(34c) the refusal must name the config dir: $(cat "$work/err")"
fi

sqlite3 "$work/db4.sqlite" "CREATE TABLE documents(collection TEXT, active INTEGER); INSERT INTO documents VALUES('himmel',1),('skills',1);"
pcfg "$work/p13.yml" himmel "$work/vault/other"
run_path "$work/p13.yml" "$work/db4.sqlite"; rc=$?
[ "$rc" -eq 3 ] || fail "(35) a DB-only collection (no path to check): expected rc 3, got $rc"
grep -q 'skills' "$work/err" || fail "(35) the refusal must name the DB-only collection: $(cat "$work/err")"

printf 'collections:\n  himmel:\n    path: /nonexistent/himmel\n  - sk-line-secret-3\nmodels:\n  embed: %s\n  rerank: %s\n  openai_base_url: %s\n' "$OR_EMBED" "$OR_RERANK" "$OR_BASE" > "$work/leak1.yml"
run_gate "$work/leak1.yml"; rc=$?
[ "$rc" -eq 3 ] || fail "(36a) an unparsed collections line: expected rc 3, got $rc"
if grep -q 'sk-line-secret-3' "$work/err"; then fail "(36a) the refusal printed the unparsed line"; fi
cfg "$work/leak2.yml" "$OR_EMBED" "$OR_RERANK" 'https://user:sk-url-secret-4@openrouter.ai/api/v1' himmel
run_gate "$work/leak2.yml"; rc=$?
[ "$rc" -eq 3 ] || fail "(36b) userinfo in the base URL: expected rc 3, got $rc"
if grep -q 'sk-url-secret-4' "$work/err"; then fail "(36b) the refusal printed the base URL userinfo"; fi
cfg "$work/leak3.yml" "$OR_EMBED" "$OR_RERANK" 'http://user:sk-url-secret-5@evil.example/v1' himmel
run_gate "$work/leak3.yml"; rc=$?
[ "$rc" -eq 3 ] || fail "(36c) insecure base URL with userinfo: expected rc 3, got $rc"
if grep -q 'sk-url-secret-5' "$work/err"; then fail "(36c) the insecure-endpoint refusal printed the userinfo"; fi
cfg "$work/leak4.yml" "$OR_EMBED" "$OR_RERANK" 'http://evil.example/sk-path-secret-7/v1' himmel
run_gate "$work/leak4.yml"; rc=$?
[ "$rc" -eq 3 ] || fail "(36d) insecure base URL with a secret in the path: expected rc 3, got $rc"
if grep -q 'sk-path-secret-7' "$work/err"; then fail "(36d) the insecure-endpoint refusal printed the URL path"; fi

printf 'collections:\n  salus:\n    path: /nonexistent/salus\n' > "$work/s1.yml"
run_gate "$work/s1.yml"; rc=$?
[ "$rc" -eq 3 ] || fail "(37a) a salus index with no models block: expected rc 3, got $rc"
grep -q 'explicit local' "$work/err" || fail "(37a) the refusal must ask for explicit local models: $(cat "$work/err")"
printf 'collections:\n  salus:\n    path: /nonexistent/salus\nmodels:\n  embed: %s\n' "$LOCAL_EMBED" > "$work/s2.yml"
run_gate "$work/s2.yml"; rc=$?
[ "$rc" -eq 3 ] || fail "(37b) a salus index missing the rerank model: expected rc 3, got $rc"
printf 'collections:\n  salus:\n    path: /nonexistent/salus\nmodels:\n  embed: %s\n  rerank: hf:x/y/z.gguf\n' "$LOCAL_EMBED" > "$work/s3.yml"
run_gate "$work/s3.yml"; rc=$?
[ "$rc" -eq 0 ] || fail "(37c) a salus index with explicit local embed and rerank: expected rc 0, got $rc: $(cat "$work/err")"

cfg "$work/k1.yml" "$OR_EMBED" "$OR_RERANK" "$OR_BASE" himmel
( unset QMD_OPENAI_API_KEY; QMD_GATE_REQUIRE_KEY=1 run_gate "$work/k1.yml" ); rc=$?
[ "$rc" -eq 3 ] || fail "(38a) remote role with no key in the env: expected rc 3, got $rc"
grep -q 'QMD_OPENAI_API_KEY' "$work/err" || fail "(38a) the refusal must name QMD_OPENAI_API_KEY: $(cat "$work/err")"
QMD_GATE_REQUIRE_KEY=1 QMD_OPENAI_API_KEY=sk-env-secret-6 run_gate "$work/k1.yml"; rc=$?
[ "$rc" -eq 0 ] || fail "(38b) remote role with the key in the env: expected rc 0, got $rc: $(cat "$work/err")"
if grep -q 'sk-env-secret-6' "$work/err"; then fail "(38b) the gate printed the key"; fi
cfg "$work/k3.yml" "openai:local-embed" "$LOCAL_EMBED" http://127.0.0.1:8080/v1 himmel
QMD_GATE_REQUIRE_KEY=1 run_gate "$work/k3.yml"; rc=$?
[ "$rc" -eq 0 ] || fail "(38c) a loopback endpoint needs no key: expected rc 0, got $rc: $(cat "$work/err")"

mkdir -p "$work/bun/bin" "$work/home" "$work/cfg" "$work/cache"
cat > "$work/bun/bin/qmd" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$work/qmd-calls"
touch "$work/started"
case " \$* " in
  *" --index "*)
    name=""; prev=""; for a in "\$@"; do [ "\$prev" = --index ] && name="\$a"; prev="\$a"; done
    mkdir -p "$work/cache/qmd"
    sleep 20 </dev/null >/dev/null 2>&1 &
    echo \$! > "$work/cache/qmd/mcp-\$name.pid"
    printf '1024 00:01 bun /x/qmd.js %s\n' "\$*" > "$work/ps-row" ;;
esac
exit 0
EOF
chmod +x "$work/bun/bin/qmd"
cat > "$work/ps" <<EOF
#!/usr/bin/env bash
kill -0 "\${!#}" 2>/dev/null || exit 1
cat "$work/ps-row"
EOF
chmod +x "$work/ps"
cat > "$work/curl" <<EOF
#!/usr/bin/env bash
if [ -f "$work/started" ]; then
  printf '%s' '{"result":{"serverInfo":{"name":"qmd","version":"1"}}}'
fi
exit 0
EOF
chmod +x "$work/curl"

launch() {
  rm -f "$work/started" "$work/qmd-calls"
  local idx="${1:-index}"
  env -i PATH="$PATH" HOME="$work/home" BUN_INSTALL="$work/bun" QMD_CONFIG_DIR="$work/cfg" \
    XDG_CACHE_HOME="$work/cache" QMD_CURL="$work/curl" QMD_PS="$work/ps" QMD_MCP_URL=http://localhost:1/mcp \
    QMD_DAEMON_ENV_FILE="$work/daemon0.env" QMD_INDEX_NAME="$idx" ${QMD_JINA_GATE:+QMD_JINA_GATE="$QMD_JINA_GATE"} \
    bash "$ensure" >"$work/out" 2>"$work/err"
}

cp "$work/a.yml" "$work/cfg/index.yml"
launch index; rc=$?
[ "$rc" -eq 1 ] || fail "(11) launcher on salus+remote: expected rc 1, got $rc: $(cat "$work/err")"
[ ! -e "$work/started" ] || fail "(11) launcher STARTED qmd despite the refusal"
grep -q 'salus' "$work/err" || fail "(11) the launcher refusal must name salus"

printf 'QMD_OPENAI_API_KEY=sk-test-remote\n' > "$work/daemon0.env"; chmod 600 "$work/daemon0.env"
cp "$work/c.yml" "$work/cfg/index.yml"
launch index; rc=$?
[ "$rc" -eq 0 ] || fail "(12) launcher on the non-salus remote index: expected rc 0, got $rc: $(cat "$work/err")"
[ -e "$work/started" ] || fail "(12) launcher did not start qmd"

cp "$work/d.yml" "$work/cfg/index.yml"
QMD_JINA_GATE=/nonexistent/gate.mjs launch index; rc=$?
[ "$rc" -eq 0 ] || fail "(13) local config with no gate script: expected rc 0, got $rc: $(cat "$work/err")"

cp "$work/c.yml" "$work/cfg/index.yml"
QMD_JINA_GATE=/nonexistent/gate.mjs launch index; rc=$?
[ "$rc" -eq 1 ] || fail "(14) remote config with no gate script: expected rc 1, got $rc"
[ ! -e "$work/started" ] || fail "(14) launcher STARTED qmd with no gate to vet the config"

cp "$work/d.yml" "$work/cfg/salus.yml"
cp "$work/a.yml" "$work/cfg/index.yml"
launch salus; rc=$?
[ "$rc" -eq 0 ] || fail "(15) salus index launcher: expected rc 0, got $rc: $(cat "$work/err")"
grep -q -- '--index salus' "$work/qmd-calls" || fail "(15) qmd was not started with --index salus: $(cat "$work/qmd-calls")"

cp "$work/a.yml" "$work/cfg/salus.yml"
launch salus; rc=$?
[ "$rc" -eq 1 ] || fail "(16) salus index with a remote model: expected rc 1, got $rc"

cp "$work/j.yml" "$work/cfg/index.yml"
launch index; rc=$?
[ "$rc" -eq 1 ] || fail "(17) launcher on flow-style salus+remote: expected rc 1, got $rc"
[ ! -e "$work/started" ] || fail "(17) launcher STARTED qmd on a flow-style salus+remote config"

env -u QMD_OPENAI_BASE_URL QMD_EMBED_MODEL="$LOCAL_EMBED" QMD_RERANK_MODEL="$LOCAL_EMBED" node "$gate" "$work/a.yml" 2>"$work/err"; rc=$?
[ "$rc" -eq 3 ] || fail "(18) local env over a salus+remote file: expected rc 3, got $rc"
grep -q 'salus' "$work/err" || fail "(18) the refusal must name salus"
cfg "$work/k.yml" "$REMOTE_EMBED" "$LOCAL_EMBED" https://openrouter.ai/api/v1 himmel
env QMD_OPENAI_BASE_URL=http://localhost:9/v1 node "$gate" "$work/k.yml" 2>"$work/err"; rc=$?
[ "$rc" -eq 0 ] || fail "(18b) a clean remote file must not be refused by an env base url: rc $rc"
cfg "$work/k2.yml" "$REMOTE_EMBED" "$LOCAL_EMBED" https://openrouter.ai/api/v1 salus
env QMD_OPENAI_BASE_URL=http://localhost:9/v1 node "$gate" "$work/k2.yml" 2>"$work/err"; rc=$?
[ "$rc" -eq 3 ] || fail "(18c) a salus file naming a remote model must not be rescued by a loopback env base url: expected rc 3, got $rc"

command -v sqlite3 >/dev/null 2>&1 || fail "(19) sqlite3 is required for this suite"
sqlite3 "$work/db.sqlite" "CREATE TABLE documents(collection TEXT, active INTEGER); INSERT INTO documents VALUES('himmel',1),('salus',1);"
run_gate "$work/k.yml" "$work/db.sqlite"; rc=$?
[ "$rc" -eq 3 ] || fail "(19) active salus document in the DB: expected rc 3, got $rc"
grep -q 'salus' "$work/err" || fail "(19) the refusal must name salus"
sqlite3 "$work/db2.sqlite" "CREATE TABLE documents(collection TEXT, active INTEGER); INSERT INTO documents VALUES('himmel',1),('salus',0);"
run_gate "$work/k.yml" "$work/db2.sqlite"; rc=$?
[ "$rc" -eq 0 ] || fail "(19b) inactive salus document must not refuse: rc $rc: $(cat "$work/err")"

printf 'not a database' > "$work/bad.sqlite"
run_gate "$work/k.yml" "$work/bad.sqlite"; rc=$?
[ "$rc" -eq 3 ] || fail "(20) unreadable DB: expected rc 3, got $rc"
run_gate "$work/k.yml" "$work/absent.sqlite"; rc=$?
[ "$rc" -eq 0 ] || fail "(20b) absent DB: expected rc 0, got $rc"

mkdir -p "$work/cache/qmd"
sqlite3 "$work/cache/qmd/index.sqlite" "CREATE TABLE documents(collection TEXT, active INTEGER); INSERT INTO documents VALUES('himmel',1),('salus',1);"
cp "$work/c.yml" "$work/cfg/index.yml"
rm -f "$work/started"
launch index; rc=$?
[ "$rc" -eq 1 ] || fail "(21) remote config over a DB with active salus docs: expected rc 1, got $rc"
[ ! -e "$work/started" ] || fail "(21) launcher STARTED qmd over a DB holding salus documents"
grep -q 'salus' "$work/err" || fail "(21) the launcher refusal must name salus"
rm -f "$work/cache/qmd/index.sqlite"

cat > "$work/bun/bin/qmd" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$work/qmd-calls"
printf 'key=%s\n' "\${QMD_OPENAI_API_KEY:+set}" >> "$work/qmd-env"
printf 'provider=%s\nbatch=%s\nconc=%s\nunlisted=%s\nqueue=%s\n' "\${QMD_OPENAI_PROVIDER-}" "\${QMD_OPENAI_EMBED_BATCH_SIZE-}" "\${QMD_OPENAI_EMBED_CONCURRENCY-}" "\${QMD_OPENAI_UNLISTED-}" "\${QMD_QUERY_MAX_QUEUED-}" >> "$work/qmd-env"
touch "$work/started"
exit 0
EOF
launch_key() {
  rm -f "$work/started" "$work/qmd-calls" "$work/qmd-env"
  env -i PATH="$PATH" HOME="$work/home" BUN_INSTALL="$work/bun" QMD_CONFIG_DIR="$work/cfg" \
    XDG_CACHE_HOME="$work/cache" QMD_CURL="$work/curl" QMD_MCP_URL=http://localhost:1/mcp \
    QMD_DAEMON_ENV_FILE="$work/daemon.env" "$@" \
    bash "$ensure" >"$work/out" 2>"$work/err"
}
cp "$work/or1.yml" "$work/cfg/index.yml"

rm -f "$work/daemon.env"
launch_key; rc=$?
[ "$rc" -eq 1 ] || fail "(39) remote config with no daemon key: expected rc 1, got $rc: $(cat "$work/err")"
[ ! -e "$work/started" ] || fail "(39) launcher STARTED a remote-model daemon with no key"

launch_key QMD_OPENAI_API_KEY=sk-session-secret-7; rc=$?
[ "$rc" -eq 1 ] || fail "(40) key only in the session env: expected rc 1, got $rc"
[ ! -e "$work/started" ] || fail "(40) launcher started a daemon on a session-env key"
if grep -q 'sk-session-secret-7' "$work/err" "$work/out"; then fail "(40) the launcher printed the key"; fi

printf 'QMD_OPENAI_API_KEY=sk-file-secret-8\n' > "$work/daemon.env"; chmod 600 "$work/daemon.env"
launch_key; rc=$?
[ "$rc" -eq 0 ] || fail "(41) remote config with the daemon env file: expected rc 0, got $rc: $(cat "$work/err")"
grep -q '^key=set$' "$work/qmd-env" || fail "(41) the daemon did not get the key: $(cat "$work/qmd-env")"
if grep -q 'sk-file-secret-8' "$work/err" "$work/out" "$work/qmd-calls"; then fail "(41) the key leaked into argv or output"; fi

chmod 644 "$work/daemon.env"
launch_key; rc=$?
[ "$rc" -eq 1 ] || fail "(42) a 0644 daemon env file: expected rc 1, got $rc"
[ ! -e "$work/started" ] || fail "(42) launcher used a world-readable key file"
chmod 600 "$work/daemon.env"

cp "$work/d.yml" "$work/cfg/index.yml"
launch_key QMD_OPENAI_API_KEY=sk-session-secret-9; rc=$?
[ "$rc" -eq 0 ] || fail "(43) local config: expected rc 0, got $rc: $(cat "$work/err")"
grep -q '^key=$' "$work/qmd-env" || fail "(43) a local daemon was handed a provider key: $(cat "$work/qmd-env")"

printf 'collections:\n  salus:\n    path: /nonexistent/salus\n    pattern: "**/*.md"\nmodels:\n  embed: OpenAI:qwen/qwen3-embedding-8b\n  rerank: %s\n  openai_base_url: %s\n' "$LOCAL_EMBED" "$OR_BASE" > "$work/cfg/index.yml"
launch_key; rc=$?
[ "$rc" -eq 1 ] || fail "(44) OpenAI: (mixed case) model on a salus index: expected rc 1, got $rc: $(cat "$work/err")"
[ ! -e "$work/started" ] || fail "(44) launcher STARTED qmd on a mixed-case remote salus config"
rm -f "$work/daemon.env"

cp "$work/or1.yml" "$work/cfg/index.yml"
printf 'QMD_OPENAI_API_KEY=sk-file-secret-11\nQMD_OPENAI_PROVIDER=openrouter-fast_1.0\nQMD_OPENAI_EMBED_BATCH_SIZE=64\nQMD_OPENAI_EMBED_CONCURRENCY=8\nQMD_OPENAI_UNLISTED=leak\n' > "$work/daemon.env"; chmod 600 "$work/daemon.env"
launch_key; rc=$?
[ "$rc" -eq 0 ] || fail "(48) tuning env file: expected rc 0, got $rc: $(cat "$work/err")"
grep -q '^provider=openrouter-fast_1.0$' "$work/qmd-env" || fail "(48) PROVIDER did not reach the daemon: $(cat "$work/qmd-env")"
grep -q '^batch=64$' "$work/qmd-env" || fail "(48) EMBED_BATCH_SIZE did not reach the daemon: $(cat "$work/qmd-env")"
grep -q '^conc=8$' "$work/qmd-env" || fail "(48) EMBED_CONCURRENCY did not reach the daemon: $(cat "$work/qmd-env")"
grep -q '^unlisted=$' "$work/qmd-env" || fail "(48) an unlisted name reached the daemon: $(cat "$work/qmd-env")"

printf 'QMD_OPENAI_API_KEY=sk-file-secret-12\nQMD_OPENAI_PROVIDER=bad value;x\nQMD_OPENAI_EMBED_BATCH_SIZE=abc\nQMD_OPENAI_EMBED_CONCURRENCY=0\n' > "$work/daemon.env"
launch_key; rc=$?
[ "$rc" -eq 0 ] || fail "(49) invalid tuning values: expected rc 0, got $rc: $(cat "$work/err")"
grep -q '^key=set$' "$work/qmd-env" || fail "(49) the key was lost: $(cat "$work/qmd-env")"
grep -q '^provider=$' "$work/qmd-env" || fail "(49) an invalid PROVIDER reached the daemon: $(cat "$work/qmd-env")"
grep -q '^batch=$' "$work/qmd-env" || fail "(49) a non-integer BATCH_SIZE reached the daemon: $(cat "$work/qmd-env")"
grep -q '^conc=$' "$work/qmd-env" || fail "(49) a zero CONCURRENCY reached the daemon: $(cat "$work/qmd-env")"
rm -f "$work/daemon.env"

printf 'QMD_OPENAI_API_KEY=sk-file-secret-13\nQMD_QUERY_MAX_QUEUED=2\n' > "$work/daemon.env"; chmod 600 "$work/daemon.env"
launch_key; rc=$?
[ "$rc" -eq 0 ] || fail "(50) queue cap env file: expected rc 0, got $rc: $(cat "$work/err")"
grep -q '^queue=2$' "$work/qmd-env" || fail "(50) QUERY_MAX_QUEUED did not reach the daemon: $(cat "$work/qmd-env")"
printf 'QMD_OPENAI_API_KEY=sk-file-secret-14\nQMD_QUERY_MAX_QUEUED=0\n' > "$work/daemon.env"; chmod 600 "$work/daemon.env"
launch_key; rc=$?
[ "$rc" -eq 0 ] || fail "(50) zero queue cap: expected rc 0, got $rc: $(cat "$work/err")"
grep -q '^queue=$' "$work/qmd-env" || fail "(50) a zero QUERY_MAX_QUEUED reached the daemon: $(cat "$work/qmd-env")"
rm -f "$work/daemon.env"

OR_PIN_E='openai:qwen/qwen3-embedding-8b'
OR_PIN_R='openai:cohere/rerank-4-fast'
OR_URL='https://openrouter.ai/api/v1'
mkdir -p "$work/proj/.qmd" "$work/proj/sub/deep" "$work/clean" "$work/yamlproj/.qmd"
cfg "$work/glob.yml" "$LOCAL_EMBED" "$LOCAL_EMBED" - himmel
printf 'collections:\n  salus:\n    path: /nonexistent/salus\nmodels:\n  embed: %s\n  rerank: %s\n  openai_base_url: %s\n' "$OR_PIN_E" "$OR_PIN_R" "$OR_URL" > "$work/proj/.qmd/index.yml"
run_res() {
  local d="$1"; shift
  ( cd "$d" && env -u QMD_EMBED_MODEL -u QMD_RERANK_MODEL -u QMD_GENERATE_MODEL -u QMD_OPENAI_BASE_URL CLAUDE_GLM_CONFIG_DIR="$work/none" QMD_CONFIG_DIR="$work/qc-none" "$@" node "$gate" --resolve "$work/glob.yml" 2>"$work/err" )
}
run_res "$work/proj"; rc=$?
[ "$rc" -eq 3 ] || fail "(46a) project-local salus + remote route from its own dir: expected rc 3, got $rc: $(cat "$work/err")"
grep -q 'salus' "$work/err" || fail "(46a) the refusal must name salus: $(cat "$work/err")"
grep -q "$work/proj/.qmd/index.yml" "$work/err" || fail "(46a) the refusal must name the project-local file: $(cat "$work/err")"
run_res "$work/proj/sub/deep"; rc=$?
[ "$rc" -eq 3 ] || fail "(46b) the cwd walk must find .qmd/index.yml from a deeper dir: expected rc 3, got $rc"
run_res "$work/clean"; rc=$?
[ "$rc" -eq 0 ] || fail "(46c) no project-local config: the global (local-model) config applies: expected rc 0, got $rc: $(cat "$work/err")"
printf 'collections:\n  himmel:\n    path: /nonexistent/h\nmodels:\n  embed: %s\n  rerank: %s\n  openai_base_url: %s\n' "$OR_PIN_E" "$OR_PIN_R" "$OR_URL" > "$work/yamlproj/.qmd/index.yml"
printf 'collections:\n  salus:\n    path: /nonexistent/salus\nmodels:\n  embed: %s\n  rerank: %s\n  openai_base_url: %s\n' "$OR_PIN_E" "$OR_PIN_R" "$OR_URL" > "$work/yamlproj/.qmd/index.yaml"
run_res "$work/yamlproj"; rc=$?
[ "$rc" -eq 3 ] || fail "(46d) index.yaml must be the file checked when both exist: expected rc 3, got $rc"
printf 'collections:\n  himmel:\n    path: /nonexistent/h\nmodels:\n  embed: %s\n  rerank: %s\n  openai_base_url: %s\n' "$OR_PIN_E" "$OR_PIN_R" "$OR_URL" > "$work/proj/.qmd/index.yml"
run_res "$work/proj"; rc=$?
[ "$rc" -eq 0 ] || fail "(46e) clean remote project-local config: expected rc 0, got $rc: $(cat "$work/err")"
if [ "$(id -u)" -ne 0 ]; then
  chmod 000 "$work/proj/.qmd/index.yml"
  run_res "$work/proj"; rc=$?
  chmod 600 "$work/proj/.qmd/index.yml"
  [ "$rc" -ne 0 ] || fail "(46f) an unreadable project-local config must fail closed, got rc 0"
fi

printf 'collections:\n  salus:\n    path: /nonexistent/salus\nmodels:\n  embed: %s\n  rerank: %s\n' "$LOCAL_EMBED" "$LOCAL_EMBED" > "$work/proj/.qmd/index.yml"
for ev in QMD_EMBED_MODEL QMD_RERANK_MODEL QMD_GENERATE_MODEL; do
  run_res "$work/proj" "$ev=$OR_PIN_E" "QMD_OPENAI_BASE_URL=$OR_URL"; rc=$?
  [ "$rc" -eq 3 ] || fail "(47) $ev=openai:... with a project-local salus config: expected rc 3, got $rc: $(cat "$work/err")"
done
run_res "$work/proj"; rc=$?
[ "$rc" -eq 0 ] || fail "(47) project-local salus on local models, no env: expected rc 0, got $rc: $(cat "$work/err")"

prov() { run_gate --provider "$1"; }
cfg "$work/p1.yml" "$LOCAL_EMBED" "$LOCAL_EMBED" https://openrouter.ai/api/v1 himmel
[ "$(prov "$work/p1.yml")" = openrouter ] || fail "(48a) openrouter base URL: expected the line 'openrouter'"
cfg "$work/p2.yml" "$LOCAL_EMBED" "$LOCAL_EMBED" https://OpenRouter.AI/api/v1 himmel
[ "$(prov "$work/p2.yml")" = openrouter ] || fail "(48b) an uppercase OpenRouter host: expected 'openrouter'"
cfg "$work/p3.yml" "$LOCAL_EMBED" "$LOCAL_EMBED" https://api.jina.ai/v1 himmel
[ "$(prov "$work/p3.yml")" = api.jina.ai-unrecognised ] || fail "(48c) a Jina base URL is no known provider"
cfg "$work/p3.yml" openai:jina-embeddings-v3 "$LOCAL_EMBED" https://api.jina.ai/v1 himmel
run_gate "$work/p3.yml"; rc=$?
[ "$rc" -eq 3 ] || fail "(48c) Jina is refused, also for what OpenRouter may receive: expected rc 3, got $rc"
grep -q 'not a recognised provider' "$work/err" || fail "(48c) the refusal must say why: $(cat "$work/err")"
cfg "$work/p4.yml" "$LOCAL_EMBED" "$LOCAL_EMBED" https://openrouter.ai./api/v1 himmel
case "$(prov "$work/p4.yml")" in *-unrecognised) ;; *) fail "(48d) a trailing-dot OpenRouter host is not openrouter: expected an '-unrecognised' provider" ;; esac
cfg "$work/p5.yml" "$LOCAL_EMBED" "$LOCAL_EMBED" - himmel
[ "$(prov "$work/p5.yml")" = openai-unconfigured ] || fail "(48e) no base URL anywhere: expected 'openai-unconfigured'"
[ "$(QMD_OPENAI_BASE_URL=https://openrouter.ai/api/v1 node "$gate" --provider "$work/p5.yml" 2>/dev/null)" = openrouter ] || fail "(48f) the QMD_OPENAI_BASE_URL fallback: expected 'openrouter'"
cfg "$work/p6.yml" "$LOCAL_EMBED" "$LOCAL_EMBED" http://localhost:8080/v1 himmel
[ "$(prov "$work/p6.yml")" = local ] || fail "(48g) a loopback base URL: expected 'local'"
printf 'collections:\n  himmel:\n    path: /nonexistent/himmel\nmodels:\n  embed: %s\n  openai_base_url: https://openrouter.ai/api/v1\n\f\n  openai_base_url: http://localhost:8080/v1\n' "$LOCAL_EMBED" > "$work/p7.yml"
[ "$(prov "$work/p7.yml")" = local ] || fail "(48h) a form-feed line inside models: must not end the section: expected 'local'"
printf '\357\273\277models:\n  embed: %s\n  openai_base_url: https://openrouter.ai/api/v1\n' "$LOCAL_EMBED" > "$work/p8.yml"
[ "$(prov "$work/p8.yml")" = openrouter ] || fail "(48i) a BOM before models: is stripped: expected 'openrouter'"
prov "$work/missing.yml" >/dev/null; rc=$?
[ "$rc" -eq 2 ] || fail "(48j) an unreadable config: expected rc 2, got $rc"


open_tree="$work/open"
mkdir -p "$open_tree/scripts/qmd" "$open_tree/scripts/guardrails" "$open_tree/scripts/lib" "$work/bl/.himmel"
cp "$repo_root/scripts/qmd/qmd-jina-gate.mjs" "$repo_root/scripts/qmd/qmd-collection-corpus.json" "$open_tree/scripts/qmd/"
for f in guardrails/egress-matrix-eval.mjs lib/salus-model-blocklist.mjs lib/salus-blocklist-entry.cjs lib/policy-home.cjs lib/config-seam-gate.sh lib/chokepoint-seam-guard.sh lib/qmd-collection-files.py; do
  [ ! -f "$repo_root/scripts/$f" ] || cp "$repo_root/scripts/$f" "$open_tree/scripts/$f"
done
node -e '
const fs = require("fs"), m = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
m.rules.unshift({ corpus: "salus", provider: "openrouter", purpose: "*", verdict: "allow+log", why: "test fixture" });
fs.writeFileSync(process.argv[2], JSON.stringify(m));' "$repo_root/scripts/guardrails/egress-matrix.json" "$open_tree/scripts/guardrails/egress-matrix.json"
blocklist() { printf '{"egress":{"openrouter_salus_blocked":%s}}' "$1" > "$work/bl/.himmel/config.json"; }
gate_with() {
  local g="$1" c="$2"; shift 2
  env -u QMD_EMBED_MODEL -u QMD_RERANK_MODEL -u QMD_GENERATE_MODEL -u QMD_OPENAI_BASE_URL HOME="$work/bl" HIMMEL_POLICY_FOLLOWS_HOME=1 "$@" node "$g" "$c" 2>"$work/err"
}
open_gate="$open_tree/scripts/qmd/qmd-jina-gate.mjs"
: > "$work/stub.log"
node -e '
const [log, portFile] = process.argv.slice(1), fs = require("fs");
require("http").createServer((q, r) => { fs.appendFileSync(log, q.url + "\n"); r.end("{}"); })
  .listen(0, "127.0.0.1", function () { fs.writeFileSync(portFile, String(this.address().port)); });' "$work/stub.log" "$work/stub-port" &
stub_pid=$!
trap 'kill "$stub_pid" 2>/dev/null; rm -rf "$work"' EXIT
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25; do [ -s "$work/stub-port" ] && break; sleep 0.2; done
send_if_cleared() {
  : > "$work/stub.log"
  gate_with "$@" || return $?
  curl -s --noproxy '*' "http://127.0.0.1:$(cat "$work/stub-port")/embeddings" >/dev/null
}
cfg "$work/bs.yml" "$LOCAL_EMBED" "$LOCAL_EMBED" "$OR_BASE" salus
cfg "$work/bn.yml" "$OR_EMBED" "$OR_RERANK" "$OR_BASE" himmel luna
printf '  generate: %s\n' "$OR_GENERATE" >> "$work/bn.yml"
for row in "embed|QMD_EMBED_MODEL=$OR_EMBED|qwen|Qwen/Qwen3-Embedding-8B" \
  "rerank|QMD_RERANK_MODEL=$OR_RERANK|cohere|cohere/rerank-4-fast" \
  "generate|QMD_GENERATE_MODEL=$OR_GENERATE|google|google/gemini-2.5-flash-lite"; do
  IFS='|' read -r role setting vendor full <<< "$row"
  for entry in "$vendor" "$full"; do
    blocklist "[\"$entry\"]"
    send_if_cleared "$open_gate" "$work/bs.yml" "$setting"; rc=$?
    [ "$rc" -eq 3 ] || fail "(49a) salus $role with \"$entry\" blocked: expected rc 3, got $rc"
    grep -q "$role model .* is blocked for salus" "$work/err" || fail "(49a) the $role refusal must name the blocklist: $(cat "$work/err")"
    [ ! -s "$work/stub.log" ] || fail "(49a) a request left for salus $role with \"$entry\" blocked"
  done
  blocklist '["deepseek","qwen/other-model"]'
  send_if_cleared "$open_gate" "$work/bs.yml" "$setting"; rc=$?
  [ "$rc" -eq 0 ] || fail "(49b) salus $role on an allowed vendor under a matrix that opens it: expected rc 0, got $rc: $(cat "$work/err")"
  [ -s "$work/stub.log" ] || fail "(49b) stub control: the allowed $role request never reached the stub"
  for list in '"qwen"' null '[7]' '["q wen"]'; do
    blocklist "$list"
    send_if_cleared "$open_gate" "$work/bs.yml" "$setting"; rc=$?
    [ "$rc" -eq 3 ] || fail "(49c) salus $role with the malformed blocklist $list: expected rc 3, got $rc"
    grep -q 'blocklist cannot be read' "$work/err" || fail "(49c) the refusal must say the list cannot be read: $(cat "$work/err")"
  done
  printf '{not json' > "$work/bl/.himmel/config.json"
  gate_with "$open_gate" "$work/bs.yml" "$setting"; rc=$?
  [ "$rc" -eq 3 ] || fail "(49d) salus $role with a config that is not JSON: expected rc 3, got $rc"
  blocklist '[]'
  gate_with "$open_gate" "$work/bs.yml" "$setting"; rc=$?
  [ "$rc" -eq 0 ] || fail "(49e) salus $role with an empty blocklist: expected rc 0, got $rc: $(cat "$work/err")"
done
blocklist '["qwen","cohere","google"]'
gate_with "$gate" "$work/bn.yml"; rc=$?
[ "$rc" -eq 0 ] || fail "(50a) the main notes index keeps its Qwen embedder while qwen is blocked for salus: expected rc 0, got $rc: $(cat "$work/err")"
gate_with "$gate" "$work/bs.yml"; rc=$?
[ "$rc" -eq 0 ] || fail "(50b) a local Qwen salus index is not judged by the blocklist: expected rc 0, got $rc: $(cat "$work/err")"
blocklist '"broken"'
gate_with "$gate" "$work/bn.yml"; rc=$?
[ "$rc" -eq 0 ] || fail "(50c) a malformed blocklist leaves an index without salus alone: expected rc 0, got $rc: $(cat "$work/err")"
blocklist '[]'
gate_with "$gate" "$work/bs.yml" "QMD_EMBED_MODEL=$OR_EMBED"; rc=$?
[ "$rc" -eq 3 ] || fail "(50d) an empty blocklist opens nothing the shipped matrix denies: expected rc 3, got $rc"

mkdir -p "$work/named/handovers/u/salus" "$work/tree/templates/salus"
: > "$work/named/handovers/u/salus/a.md"
: > "$work/tree/templates/salus/a.md"
ncfg() {
  printf 'collections:\n  luna:\n    path: %s\n    pattern: "**/*.md"\n    ignore:\n      - "%s"\nmodels:\n  embed: %s\n  rerank: %s\n  openai_base_url: %s\n' "$work/named" "$2" "$OR_EMBED" "$OR_RERANK" "$OR_BASE" > "$1"
}
pcfg "$work/n1.yml" luna "$work/named"
run_path "$work/n1.yml"; rc=$?
[ "$rc" -eq 3 ] || fail "(51a) a folder named like the private collection inside luna: expected rc 3, got $rc"
grep -q 'private folder handovers/u/salus' "$work/err" || fail "(51a) the refusal must name the folder: $(cat "$work/err")"
ncfg "$work/n2.yml" 'handovers/**/salus/**'
run_path "$work/n2.yml"; rc=$?
[ "$rc" -eq 0 ] || fail "(51b) the same folder on the ignore list: expected rc 0, got $rc: $(cat "$work/err")"
ncfg "$work/n3.yml" 'handovers/**/salus/*.md'
run_path "$work/n3.yml"; rc=$?
[ "$rc" -eq 3 ] || fail "(51c) an ignore line that leaves a later sub-folder in: expected rc 3, got $rc"
pcfg "$work/n4.yml" himmel "$work/tree"
run_path "$work/n4.yml"; rc=$?
[ "$rc" -eq 0 ] || fail "(51d) the public template folder in himmel: expected rc 0, got $rc: $(cat "$work/err")"

mkdir -p "$work/fenced/bin"
printf '#!/bin/sh\ntouch "%s/fenced/opened"\n' "$work" >"$work/fenced/bin/sqlite3"
chmod +x "$work/fenced/bin/sqlite3"
touch "$work/fenced/index.sqlite" "$work/fenced/.maintenance.marker"
PATH="$work/fenced/bin:$PATH" run_gate "$work/d.yml" "$work/fenced/index.sqlite"; rc=$?
[ "$rc" -eq 3 ] || fail "maintenance marker must refuse local-only direct reads, got $rc"
[ ! -e "$work/fenced/opened" ] || fail "sqlite3 ran during maintenance"
grep -q maintenance "$work/err" || fail "maintenance refusal must name the marker"

echo "PASS: test-qmd-jina-gate.sh"
