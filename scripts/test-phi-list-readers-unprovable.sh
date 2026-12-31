#!/usr/bin/env bash
# Promise: a PHI list that cannot be proven absent (locked folder or parent, dangling link) denies in every non-hook reader.
# Each row runs one real reader on a fixture HOME with a listed root; the
# controls show a truly absent list is still a miss. bash 3.2-safe.
# shellcheck disable=SC2329  # the reader functions are called by name
set -u
export HIMMEL_BILLED_OK=1

HERE="$(cd "$(dirname "$0")" && pwd)"
if [ "$(id -u)" -eq 0 ]; then
  echo "[SKIP] test-phi-list-readers-unprovable.sh — root ignores mode 000, so no row can lock a folder"
  exit 0
fi
W="$(mktemp -d "${TMPDIR:?}/phi-readers.XXXXXX")" || exit 1
W="$(cd "$W" && pwd -P)"
cleanup() { chmod -R u+rwX "$W" 2>/dev/null; rm -rf "$W"; }
trap cleanup EXIT
export HIMMEL_ROUTE_LEDGER="$W/route-ledger.jsonl"

R="$W/root"
mkdir -p "$R" "$W/hand" "$W/qmdcfg" "$W/bin"
printf 'note\n' > "$R/note.md"
printf '#!/bin/sh\nexit 0\n' > "$W/bin/claude"; cp "$W/bin/claude" "$W/bin/curl"
printf '#!/bin/sh\necho call >> "%s"\n' "$W/graphify-calls" > "$W/bin/graphify"
chmod +x "$W/bin/claude" "$W/bin/graphify" "$W/bin/curl"
{
  printf 'collections:\n  himmel:\n    path: %s\n    pattern: "**/*.md"\n' "$R"
  printf 'models:\n  embed: openai:jina-embeddings-v3\n  openai_base_url: https://api.jina.ai/v1\n'
} > "$W/index.yml"

cat > "$W/py.py" <<'PY'
import errno
import importlib.util
import os
import pathlib
import sys

which, path, root = sys.argv[1], sys.argv[2], sys.argv[3]
spec = importlib.util.spec_from_file_location("sut", path)
sut = importlib.util.module_from_spec(spec)
spec.loader.exec_module(sut)
if os.environ.get("PHI_LOOKUP_FAILS"):
    real_lstat = os.lstat

    def lstat(target, *args, **kwargs):
        if os.path.basename(os.fspath(target)) in ("phi-roots", "egress-denylist"):
            raise OSError(errno.EIO, "fixture")
        return real_lstat(target, *args, **kwargs)

    os.lstat = lstat
if which == "enrich":
    corpus, why = sut.classify_vault(pathlib.Path(root))
    if corpus == "luna-personal":
        print("pass")
    else:
        print("deny" if ("guard config" in why or "protected" in why) else "error " + why)
elif which == "marked":
    print("deny" if sut.salus_marked(root) else "pass")
elif which == "parity-file":
    print("deny" if sut.phi_egress_reason(root + "/note.md") else "pass")
else:
    print("deny" if sut.terminal_phi_egress_reason(sut.norm("cat " + root + "/note.md")) else "pass")
PY

verdict() {
  if printf '%s' "$1" | grep -qE -- "$2"; then echo deny
  elif printf '%s' "$1" | grep -qE -- "$3"; then echo pass
  else printf 'error %s\n' "$1"; fi
}
in_home() {
  local h="$1"; shift
  env -u CLAUDE_GLM_CONFIG_DIR -u LUNA_VAULT -u LUNA_VAULT_PATH -u CLAUDE_OPENROUTER_CWD \
    -u CLAUDE_OPENROUTER_EGRESS_MATRIX -u QMD_EMBED_MODEL -u QMD_RERANK_MODEL -u QMD_GENERATE_MODEL \
    -u QMD_OPENAI_BASE_URL HOME="$h" HANDOVER_DIR="$W/hand" PATH="$W/bin:$PATH" "$@"
}

r_refresh() {
  local out
  rm -f "$W/graphify-calls"
  out="$(in_home "$1" GRAPHIFY_MAP_BIN="$W/bin/graphify" bash "$HERE/graphify/refresh-graph-map.sh" \
    --name phi --corpus-root "$R" --backend claude --maps-dir "$W/maps" --title PHI --slug phi-map 2>&1)"
  if printf '%s' "$out" | grep -qE 'SALUS by path|folder cannot be proven|graphify-fence: DENY'; then echo deny
  elif [ -s "$W/graphify-calls" ]; then echo pass
  else printf 'error %s\n' "$out"; fi
}
r_openrouter() {
  local out
  out="$(cd "$R" && in_home "$1" OPENROUTER_API_KEY=fixture OPENROUTER_API_BASE=http://127.0.0.1:1/api/v1 \
    bash "$HERE/claude-openrouter" 2>&1)"
  verdict "$out" 'guard config|PHI-marked' 'egress-matrix cell'
}
r_lane() {
  local out
  # shellcheck disable=SC2016  # expands in the child shell
  out="$(in_home "$1" HIMMEL_CLAUDE_LANE=openrouter bash -c '. "$1" && claude_lane_egress "$2"' _ "$HERE/lib/claude-lane.sh" "$R" 2>&1)"
  verdict "$out" 'guard config|salus' 'no known corpus'
}
r_qmd() {
  local rc=0
  in_home "$1" QMD_CONFIG_DIR="$W/qmdcfg" node "$HERE/qmd/qmd-jina-gate.mjs" "$W/index.yml" >/dev/null 2>"$W/qmd.err" || rc=$?
  case "$rc" in 0) echo pass ;; 3) echo deny ;; *) echo "error rc=$rc $(cat "$W/qmd.err")" ;; esac
}
r_telegram() {
  local out
  out="$(in_home "$1" bun "$HERE/telegram/phi-egress-guard-verdict.ts" "$R" "$1/.config/claude-glm" 2>&1)"
  verdict "$out" '^DENY' '^ALLOW$'
}
r_marked() {
  local rc=0
  in_home "$1" python3 -I "$HERE/handover/chief-kit/salus_marked.py" salus "$R" >/dev/null 2>&1 || rc=$?
  case "$rc" in 0) echo deny ;; 10) echo pass ;; *) echo "error rc=$rc" ;; esac
}
r_enrich() { in_home "$1" LUNA_VAULT="$R" python3 -I "$W/py.py" enrich "$HERE/luna/enrich-chat-notes.py" "$R" 2>&1; }
r_parity_file() { in_home "$1" python3 -I "$W/py.py" parity-file "$HERE/hermes/assets/parity_guard.py" "$R" 2>&1; }
r_parity_term() { in_home "$1" python3 -I "$W/py.py" parity-term "$HERE/hermes/assets/parity_guard.py" "$R" 2>&1; }

build() {
  local d="$2/.config/claude-glm"
  mkdir -p "$2/.config" "$2/.himmel"
  printf '{"graphify":{"semantic_api_ok":true}}\n' > "$2/.himmel/config.json"
  case "$1" in
    absent) : ;;
    empty) mkdir -p "$d" ;;
    listed) mkdir -p "$d" && printf '%s\n' "$R" > "$d/phi-roots" ;;
    folder) mkdir -p "$d" && printf '%s\n' "$R" > "$d/phi-roots" && chmod 000 "$d" ;;
    parent) mkdir -p "$d" && printf '%s\n' "$R" > "$d/phi-roots" && chmod 000 "$2/.config" ;;
    dirlink) ln -s "$W/nowhere" "$d" ;;
    listlink) mkdir -p "$d" && ln -s "$W/nowhere" "$d/phi-roots" ;;
  esac
}

readers="refresh openrouter lane qmd marked enrich parity_file parity_term"
if command -v bun >/dev/null 2>&1; then
  readers="$readers telegram"
else
  echo "[SKIP] the telegram rows: bun is not on PATH"
fi

fails=0 n=0
for reader in ${PHI_READERS:-$readers}; do
  for row in listed:deny folder:deny parent:deny dirlink:deny listlink:deny absent:pass empty:pass; do
    state="${row%:*}"; want="${row#*:}"; n=$((n + 1))
    h="$W/h.$n"
    build "$state" "$h" || { echo "FAIL: $reader $state (fixture)"; fails=$((fails + 1)); continue; }
    got="$("r_$reader" "$h")"
    if [ "$got" = "$want" ]; then
      echo "ok: $reader $state -> $want"
    else
      echo "FAIL: $reader $state (got $got, want $want)"; fails=$((fails + 1))
    fi
  done
done

build empty "$W/h.eio"
for reader in marked:handover/chief-kit/salus_marked.py enrich:luna/enrich-chat-notes.py parity-file:hermes/assets/parity_guard.py; do
  for fault in "":pass 1:deny; do
    want="${fault#*:}"; n=$((n + 1))
    got="$(in_home "$W/h.eio" LUNA_VAULT="$R" PHI_LOOKUP_FAILS="${fault%%:*}" python3 -I "$W/py.py" "${reader%%:*}" "$HERE/${reader#*:}" "$R" 2>&1)"
    if [ "$got" = "$want" ]; then
      echo "ok: ${reader%%:*} list lookup fault '${fault%%:*}' -> $want"
    else
      echo "FAIL: ${reader%%:*} list lookup fault '${fault%%:*}' (got $got, want $want)"; fails=$((fails + 1))
    fi
  done
done

echo "test-phi-list-readers-unprovable: $n rows, $fails failed"
[ "$fails" -eq 0 ]
