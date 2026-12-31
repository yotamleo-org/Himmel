#!/usr/bin/env bash
# scripts/eval/qmd-quality/qmd-quality.sh - qmd retrieval-quality eval over a golden set.
# Exit: 0 scored, 2 eval failed or timed out, 3 a model is not cached, 10 index maintenance or its lock, 64 usage.
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
INDEX=""
OUT=""
GOLDEN="${QMD_QUALITY_GOLDEN:-}"
MODES="lex,vec,hybrid,hybrid-rerank"
SCOPE="all"
CAND=40
SNAPSHOT=1
ORIGINAL_ARGS=("$@")

usage() {
  cat >&2 <<'USAGE'
Usage:
  qmd-quality.sh --index <index.sqlite> --out <dir> --golden <golden.jsonl>
                 [--modes lex,vec,hybrid,hybrid-rerank]
                 [--scope all|golden] [--candidate-limit N] [--no-snapshot]

The eval runs on a copy of the index, <out>/index.sqlite.
--no-snapshot runs on --index itself, which is opened read-write and can be written to: name a scratch copy only.

QMD_QUALITY_GOLDEN       the golden set when --golden is not given; the shipped set is golden/himmel.jsonl
QMD_QUALITY_MIN_QUERIES  smallest golden set accepted (default: 150)
QMD_EMBED_MODEL, QMD_RERANK_MODEL  models to try; a local one that is not in qmd's model cache is refused, not downloaded.
                         With QMD_EMBED_MODEL unset the index's own model is used; another model than the index's is refused (exit 2)
QMD_EVAL_TIMEOUT_SECS    deadline per mode (default: 1800)

Exit: 0 scored, 2 eval failed or timed out, 3 a model is not cached,
10 index maintenance is active or its lock cannot be verified, 64 usage or a golden set that is missing or too small.
USAGE
  exit 64
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --index | --out | --golden | --modes | --scope | --candidate-limit)
      [ "$#" -ge 2 ] || { echo "qmd-quality: $1 needs a value" >&2; usage; } ;;
  esac
  case "$1" in
    --index) INDEX="$2"; shift 2 ;;
    --out) OUT="$2"; shift 2 ;;
    --golden) GOLDEN="$2"; shift 2 ;;
    --modes) MODES="$2"; shift 2 ;;
    --scope) SCOPE="$2"; shift 2 ;;
    --candidate-limit) CAND="$2"; shift 2 ;;
    --snapshot) SNAPSHOT=1; shift ;;
    --no-snapshot) SNAPSHOT=0; shift ;;
    -h | --help) usage ;;
    *) echo "qmd-quality: unknown argument '$1'" >&2; usage ;;
  esac
done

[ -n "$INDEX" ] || { echo "qmd-quality: --index <index.sqlite> is required (no default: name the index explicitly)" >&2; exit 64; }
[ -n "$OUT" ] || { echo "qmd-quality: --out <dir> is required" >&2; exit 64; }
[ -f "$INDEX" ] || { echo "qmd-quality: no index at '$INDEX'" >&2; exit 64; }
[ -n "$GOLDEN" ] || { echo "qmd-quality: name the golden set with --golden <golden.jsonl> or QMD_QUALITY_GOLDEN (there is no default; the shipped set is golden/himmel.jsonl)" >&2; exit 64; }
[ -f "$GOLDEN" ] || { echo "qmd-quality: no golden set at '$GOLDEN'" >&2; exit 64; }
MIN_QUERIES="${QMD_QUALITY_MIN_QUERIES:-150}"
case "$MIN_QUERIES" in
  '' | *[!0-9]* | 0*) echo "qmd-quality: QMD_QUALITY_MIN_QUERIES must be a positive integer, got '$MIN_QUERIES'" >&2; exit 64 ;;
esac
[ "${#MIN_QUERIES}" -le 9 ] || { echo "qmd-quality: QMD_QUALITY_MIN_QUERIES must have at most 9 digits, got '$MIN_QUERIES'" >&2; exit 64; }
n_queries="$(grep -c '[^[:space:]]' "$GOLDEN")"
if [ "$n_queries" -lt "$MIN_QUERIES" ]; then
  echo "qmd-quality: golden set '$GOLDEN' has $n_queries queries; the minimum is $MIN_QUERIES (a few queries cannot tell a retrieval regression from noise)" >&2
  exit 64
fi
[ -n "$MODES" ] || { echo "qmd-quality: --modes is empty; nothing would be evaluated" >&2; exit 64; }
case "$CAND" in
  '' | *[!0-9]* | 0*) echo "qmd-quality: --candidate-limit must be a positive integer, got '$CAND'" >&2; exit 64 ;;
esac
if [ "$SNAPSHOT" -eq 1 ] && [ "$INDEX" -ef "$OUT/index.sqlite" ]; then
  echo "qmd-quality: --index is the snapshot target $OUT/index.sqlite; pick another --out" >&2
  exit 64
fi

maintenance_clear() {
  python3 -I - "$1" <<'PY_MAINTENANCE' || exit 10
import os
import sys

db = sys.argv[1]
cache = os.environ.get("XDG_CACHE_HOME") or os.path.expanduser("~/.cache")
markers = (os.environ.get("QMD_MAINTENANCE_MARKER") or os.path.join(cache, "qmd", ".maintenance.lock.marker"),
           os.path.join(os.path.dirname(os.path.abspath(db)), ".maintenance.marker"),
           os.path.join(os.path.dirname(os.path.realpath(db)), ".maintenance.marker"))
for marker in markers:
    try:
        os.lstat(marker)
    except FileNotFoundError:
        continue
    except OSError as err:
        sys.exit("qmd-quality: cannot verify maintenance marker: " + str(err))
    sys.exit("qmd-quality: maintenance active (" + marker + "); retry after maintenance completes")
PY_MAINTENANCE
}
maintenance_clear "$INDEX"
LOCK_HELPER="$HERE/../../lib/index-maintenance-lock.py"
if [ -z "${INDEX_MAINTENANCE_LOCK_FD:-}" ]; then
  exec python3 -I "$LOCK_HELPER" lock --shared --refusal-code 10 --family qmd --db "$INDEX" -- bash "$0" "${ORIGINAL_ARGS[@]}"
fi
python3 -I "$LOCK_HELPER" check-lock --family qmd --db "$INDEX" || exit 10

model_file() {
  local uri="$1" rest user file
  rest="${uri#hf:}"
  user="${rest%%/*}"
  file="${rest##*/}"
  printf 'hf_%s_%s\n' "$user" "$file"
}

embed_modes="$(printf '%s\n' "$MODES" | tr ',' '\n' | grep -vx lex)"
if [ -z "$embed_modes" ]; then
  :
elif ! command -v sqlite3 >/dev/null 2>&1; then
  echo "qmd-quality: sqlite3 not on PATH; the index's embed model was NOT checked against QMD_EMBED_MODEL" >&2
else
  if idx_models="$(sqlite3 -readonly "$INDEX" "SELECT DISTINCT model FROM content_vectors ORDER BY model;" 2>/dev/null)" && [ -n "$idx_models" ]; then
    if [ -z "${QMD_EMBED_MODEL:-}" ] && [ "$(printf '%s\n' "$idx_models" | wc -l)" -eq 1 ]; then
      QMD_EMBED_MODEL="$idx_models"; export QMD_EMBED_MODEL
      echo "qmd-quality: embed model taken from the index: $QMD_EMBED_MODEL" >&2
    else
      want="${QMD_EMBED_MODEL:-hf:ggml-org/embeddinggemma-300M-GGUF/embeddinggemma-300M-Q8_0.gguf}"
      if grep -qvxF -- "$want" <<<"$idx_models"; then
        echo "qmd-quality: embed model mismatch: eval would use '$want' but the index holds vectors from: $(printf '%s' "$idx_models" | tr '\n' ' ')" >&2
        echo "qmd-quality: set QMD_EMBED_MODEL to the index's single model, or evaluate an index built with one model" >&2
        exit 2
      fi
    fi
  fi
fi

MODELS_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/qmd/models"
need="${QMD_EMBED_MODEL:-hf:ggml-org/embeddinggemma-300M-GGUF/embeddinggemma-300M-Q8_0.gguf}"
case ",$MODES," in
  *,hybrid-rerank,* | *,hybrid-hyde,* | *,auto,*)
    need="$need ${QMD_RERANK_MODEL:-hf:ggml-org/Qwen3-Reranker-0.6B-Q8_0-GGUF/qwen3-reranker-0.6b-q8_0.gguf}" ;;
esac
case ",$MODES," in
  *,auto,*) need="$need ${QMD_GENERATE_MODEL:-hf:tobil/qmd-query-expansion-1.7B-gguf/qmd-query-expansion-1.7B-q4_k_m.gguf}" ;;
esac
for uri in $need; do
  case "$uri" in
    openai:*) continue ;;
    hf:*) f="$MODELS_DIR/$(model_file "$uri")" ;;
    *) f="$uri" ;;
  esac
  if [ ! -s "$f" ]; then
    echo "qmd-quality: model not cached (refusing to download): $uri (looked for $f)" >&2
    exit 3
  fi
done

# shellcheck source=scripts/lib/qmd-daemon-env.sh
. "$HERE/../../lib/qmd-daemon-env.sh"  # t13b-ok: sources the key loader, starts nothing
key_rc=0
qmd_daemon_key_load "${QMD_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/qmd}/index.yml" || key_rc=$?  # t13b-ok: calls the key loader, starts nothing
[ "$key_rc" -ne 10 ] || { echo "qmd-quality: $QMD_KEY_FILE_PATH holds the provider key but is readable by others (chmod 600 it)" >&2; exit 2; }
[ "$key_rc" -ne 11 ] || { echo "qmd-quality: an OpenRouter config but no provider key in $QMD_KEY_FILE_PATH" >&2; exit 2; }

case " $need " in
  *" openai:"*)
    node "$HERE/../../qmd/qmd-jina-gate.mjs" "${QMD_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/qmd}/index.yml" "$INDEX" \
      || { echo "qmd-quality: qmd-jina-gate refused the remote roles for $INDEX" >&2; exit 2; } ;;
esac

command -v bun >/dev/null 2>&1 || { echo "qmd-quality: bun not on PATH" >&2; exit 2; }
mkdir -p "$OUT" || exit 2

maintenance_clear "$INDEX"
if [ "$SNAPSHOT" -eq 1 ]; then
  command -v sqlite3 >/dev/null 2>&1 || { echo "qmd-quality: sqlite3 not on PATH (needed for the snapshot)" >&2; exit 2; }
  rm -f "$OUT/index.sqlite"
  echo "qmd-quality: snapshotting $INDEX to $OUT/index.sqlite (read-only on the source)" >&2
  sqlite3 -readonly "$INDEX" ".backup '$OUT/index.sqlite'" || { echo "qmd-quality: snapshot failed" >&2; exit 2; }
  EVAL_INDEX="$OUT/index.sqlite"
else
  EVAL_INDEX="$INDEX"
fi

# shellcheck source=scripts/lib/qmd-bounded.sh
. "$HERE/../../lib/qmd-bounded.sh"
: >"$OUT/runs.jsonl"
for mode in $(printf '%s\n' "$MODES" | tr ',' ' '); do
  maintenance_clear "$EVAL_INDEX"
  qmd_bounded "${QMD_EVAL_TIMEOUT_SECS:-1800}" bun "$HERE/run-eval.ts" --index "$EVAL_INDEX" --golden "$GOLDEN" --out "$OUT/runs-$mode.jsonl" \
    --modes "$mode" --scope "$SCOPE" --candidate-limit "$CAND"
  rc=$?
  [ "$rc" -eq 124 ] && { echo "qmd-quality: $mode passed its ${QMD_EVAL_TIMEOUT_SECS:-1800}s deadline (QMD_EVAL_TIMEOUT_SECS)" >&2; exit 2; }
  [ "$rc" -eq 0 ] || { echo "qmd-quality: run-eval $mode failed (rc=$rc)" >&2; exit 2; }
  cat "$OUT/runs-$mode.jsonl" >>"$OUT/runs.jsonl"
done
bun "$HERE/score.ts" --golden "$GOLDEN" --runs "$OUT/runs.jsonl" --ci-out "$OUT/ci.json" --cases-out "$OUT/cases.json" >"$OUT/scores.tsv" || exit 2
bun "$HERE/latency.ts" --runs "$OUT/runs.jsonl" >"$OUT/latency.tsv" || exit 2
cat "$OUT/scores.tsv"
echo
cat "$OUT/latency.tsv"
python3 "$HERE/ledger-row.py" "$OUT" --golden "$GOLDEN" --modes "$MODES" --scope "$SCOPE" \
  --candidate-limit "$CAND" --embed-model "${QMD_EMBED_MODEL:-}" --rerank-model "${QMD_RERANK_MODEL:-}" --index "$INDEX" \
  || echo "qmd-quality: WARNING eval-runs row not written" >&2
