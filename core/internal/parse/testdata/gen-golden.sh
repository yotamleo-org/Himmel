#!/usr/bin/env bash
# Promise: The parser fixtures match the shell corpus and shfmt output.
# Regenerates corpus.jsonl and golden.jsonl from the shell fixtures and the
# station's shfmt. --check exits 1 when the committed copies are stale.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || exit 1
root="$(cd "$here/../../../.." && pwd)" || exit 1
fixtures="$root/scripts/hooks/fixtures"
check=0
[ "${1:-}" = "--check" ] && check=1
command -v shfmt >/dev/null || { echo "gen-golden: shfmt not on PATH" >&2; exit 2; }

source "$root/scripts/lib/himmel-tmp.sh" || exit 1
out="$(himmel_tmp_mkdir parse-golden)" || exit 1
trap 'rm -rf "$out"' EXIT

{
  while IFS=$'\t' read -r id _ _ raw _; do
    node "$fixtures/must-pass-payload.mjs" "$raw" /worktree /primary /worktree /scratch "$out/payload" || exit 1
    jq -c --arg id "mp-$id" '{id:$id,src:.tool_input.command}' "$out/payload" || exit 1
  done < <(tail -n +2 "$fixtures/must-pass-commands.tsv")
  for f in "$fixtures"/guard-pr-check-literal-cmdpos/*.cmd; do
    jq -Rsc --arg id "cp-$(basename "$f" .cmd)" '{id: $id, src: .}' "$f" || exit 1
  done
  cat "$here/extra.jsonl" || exit 1
} >"$out/corpus.jsonl" || exit 1

while IFS= read -r row; do
  id="$(jq -r .id <<<"$row")" || exit 1
  if model="$(jq -j .src <<<"$row" | shfmt -ln bash --to-json 2>/dev/null | jq -c -f "$here/extract.jq")"; then
    jq -nc --arg id "$id" --argjson m "$model" '{id: $id, ok: true, model: $m}' || exit 1
  else
    jq -nc --arg id "$id" '{id: $id, ok: false, model: null}' || exit 1
  fi
done <"$out/corpus.jsonl" >"$out/golden.jsonl" || exit 1
printf '%s\n' "$(shfmt --version)" >"$out/shfmt-version" || exit 1

if [ "$check" = 1 ]; then
  for f in corpus.jsonl golden.jsonl shfmt-version; do
    cmp -s "$out/$f" "$here/$f" || { echo "gen-golden: $f is stale; rerun without --check" >&2; exit 1; }
  done
  exit 0
fi
cp "$out/corpus.jsonl" "$out/golden.jsonl" "$out/shfmt-version" "$here/" || exit 1
echo "gen-golden: $(wc -l <"$here/corpus.jsonl") cases, shfmt $(cat "$here/shfmt-version")"
