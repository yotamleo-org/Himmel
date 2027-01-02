#!/usr/bin/env bash
# qmd-embed-model.sh — choose qmd's embedding model per machine, and keep the
# index consistent with it.
# Exit: 0 ok, 1 usage, 2 refused, 3 model mismatch, 4 cannot verify, 5 a step failed.
set -euo pipefail

GEMMA_URI='hf:ggml-org/embeddinggemma-300M-GGUF/embeddinggemma-300M-Q8_0.gguf'
QWEN_URI='hf:Qwen/Qwen3-Embedding-0.6B-GGUF/Qwen3-Embedding-0.6B-Q8_0.gguf'
REMOTE_URI="${QMD_REMOTE_EMBED_MODEL:-openai:qwen/qwen3-embedding-8b}"
MIN_VRAM_MIB=4096
MIN_RAM_KIB=4194304

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/prim.sh
. "$HERE/../lib/prim.sh"

say()  { printf 'qmd-embed-model: %s\n' "$*"; }
warn() { printf 'WARN qmd-embed-model: %s\n' "$*" >&2; }
die()  { local c="$1"; shift; printf 'ERR qmd-embed-model: %s\n' "$*" >&2; exit "$c"; }

usage() {
    cat <<'EOF'
qmd-embed-model.sh — choose qmd's embedding model per machine, and keep the
index consistent with it. Background: docs/internals/qmd-embed-model.md

Subcommands:
  capability                 classify this host: build | query | none
  set gemma|qwen|remote [--force]   write models.embed into the qmd config
  show                       print the configured embed model URI (no index read)
  check [--index P]          configured model vs the index's vectors
  reembed --model gemma|qwen|remote [--copy F] [--qmd-bin P [--qmd-js P]]
                             build a re-embedded COPY of the index (never the live one)
  swap --copy F              swap a re-embedded copy in atomically and flip the config

Capability classes (Qwen only; gemma is allowed everywhere):
  build  an NVIDIA GPU with at least 4 GiB of VRAM, or Apple Silicon. Can embed
         a whole corpus.
  query  no such GPU, at least 4 GiB of RAM. Can embed one short query per
         search on CPU, but embedding a whole corpus is slow.
  none   less than 4 GiB of RAM. `set qwen` refuses without --force.

Exit codes:
  0 ok | 1 usage | 2 refused (capability, guard, daemon running)
  3 MISMATCH: the index holds vectors from a model other than the configured one
  4 cannot verify (sqlite3 missing, unreadable index, maintenance marker active)
  5 a step failed (copy, embed, swap)

Config and index paths follow qmd's own resolution: QMD_CONFIG_DIR, else
$XDG_CONFIG_HOME/qmd, else ~/.config/qmd (index.yml); INDEX_PATH, else
$XDG_CACHE_HOME/qmd, else ~/.cache/qmd (index.sqlite). The model resolves as
qmd does: models.embed in index.yml, else QMD_EMBED_MODEL, else gemma.
EOF
}

config_dir() {
    if [ -n "${QMD_CONFIG_DIR:-}" ]; then printf '%s\n' "$QMD_CONFIG_DIR"
    elif [ -n "${XDG_CONFIG_HOME:-}" ]; then printf '%s\n' "$XDG_CONFIG_HOME/qmd"
    else printf '%s\n' "$HOME/.config/qmd"; fi
}
config_file() { printf '%s/index.yml\n' "$(config_dir)"; }
index_file() {
    if [ -n "${INDEX_PATH:-}" ]; then printf '%s\n' "$INDEX_PATH"
    elif [ -n "${XDG_CACHE_HOME:-}" ]; then printf '%s\n' "$XDG_CACHE_HOME/qmd/index.sqlite"
    else printf '%s\n' "$HOME/.cache/qmd/index.sqlite"; fi
}

model_uri() {
    case "$1" in
        gemma) printf '%s\n' "$GEMMA_URI" ;;
        qwen)  printf '%s\n' "$QWEN_URI" ;;
        remote)
            case "$REMOTE_URI" in openai:?*) printf '%s\n' "$REMOTE_URI" ;;
                *) die 1 "QMD_REMOTE_EMBED_MODEL must be an openai:<model id> URI" ;; esac ;;
        *) die 1 "unknown model '$1' (expected gemma, qwen or remote)" ;;
    esac
}

yml_embed() {
    [ -f "$1" ] || return 0
    awk '
        /^[^[:space:]#]/ { inmodels = ($0 ~ /^models:[[:space:]]*(#.*)?$/) ; next }
        inmodels && /^[[:space:]]+embed:/ {
            v = $0; sub(/^[[:space:]]+embed:[[:space:]]*/, "", v)
            sub(/[[:space:]]+#.*$/, "", v); gsub(/^["\047]|["\047]$/, "", v)
            print v; exit
        }' "$1"
}

configured_model() {
    local m
    m="$(yml_embed "$(config_file)")"
    if [ -n "$m" ]; then printf '%s\n' "$m"
    elif [ -n "${QMD_EMBED_MODEL:-}" ]; then printf '%s\n' "$QMD_EMBED_MODEL"
    else printf '%s\n' "$GEMMA_URI"; fi
}

write_yml_embed() {
    local file="$1" uri="$2" db="${3:-}" rw="${4:-}" tmp
    [ -n "$db" ] || db="$(index_file)"
    mkdir -p "$(dirname "$file")"
    tmp="$file.tmp.$$"
    if [ -f "$file" ]; then
        awk -v uri="$uri" '
            function emit() { print "  embed: " uri; done = 1 }
            /^[^[:space:]#]/ {
                if (inmodels && !done) emit()
                inmodels = ($0 ~ /^models:[[:space:]]*(#.*)?$/)
                if ($0 ~ /^models:[[:space:]]*(null|~|\{\})[[:space:]]*(#.*)?$/) {
                    sub(/^models:[[:space:]]*(null|~|\{\})/, "models:")
                    print; emit(); inmodels = 0; next
                }
                print; next
            }
            inmodels && /^[[:space:]]+embed:/ { if (!done) emit(); next }
            { print }
            END {
                if (inmodels && !done) emit()
                else if (!done) { print "models:"; emit() }
            }' "$file" >"$tmp" || { rm -f "$tmp"; return 1; }
    else
        printf 'models:\n  embed: %s\n' "$uri" >"$tmp" || return 1
    fi
    egress_gate_ok "$tmp" "$db" "$rw" || { rm -f "$tmp"; return 2; }
    # prim-ok: after the index swap, publish the validated stage without atomic_write's second allocation.
    mv -f "$tmp" "$file"
}

egress_gate_ok() {
    local remote=0
    case "${QMD_EMBED_MODEL:-}${QMD_RERANK_MODEL:-}${QMD_GENERATE_MODEL:-}" in *openai:*) remote=1 ;; esac
    if [ "$remote" -eq 0 ] && ! grep -Eqs '^[^#]*(openai:|\\)' "$1"; then return 0; fi
    command -v node >/dev/null 2>&1 || { warn "node is missing; cannot check the egress gate for $1"; return 1; }
    [ -f "$HERE/../qmd/qmd-jina-gate.mjs" ] || { warn "qmd-jina-gate.mjs is missing; refusing to write a remote model"; return 1; }
    if [ "${3:-}" = rw ]; then
        node "$HERE/../qmd/qmd-jina-gate.mjs" --rw-fallback "$1" "$2" >&2
    else
        node "$HERE/../qmd/qmd-jina-gate.mjs" "$1" "$2" >&2
    fi
}

capability() {
    local vram="" mem_kib="" os arch
    os="$(uname -s 2>/dev/null || echo unknown)"
    arch="$(uname -m 2>/dev/null || echo unknown)"
    if [ "$os" = Darwin ] && [ "$arch" = arm64 ]; then
        printf 'build\tApple Silicon (Metal)\n'; return 0
    fi
    local smi="${QMD_EMBED_NVIDIA_SMI:-nvidia-smi}"
    if command -v "$smi" >/dev/null 2>&1; then
        vram="$("$smi" --query-gpu=memory.total --format=csv,noheader,nounits 2>/dev/null \
            | tr -d ' \r' | sort -n | tail -1 || true)"
        case "$vram" in ''|*[!0-9]*) vram="" ;; esac
    fi
    if [ -n "$vram" ] && [ "$vram" -ge "$MIN_VRAM_MIB" ]; then
        printf 'build\tNVIDIA GPU, %s MiB VRAM\n' "$vram"; return 0
    fi
    if [ "$os" = Darwin ]; then
        mem_kib=$(( $(sysctl -n hw.memsize 2>/dev/null || echo 0) / 1024 ))
    else
        mem_kib="$(awk '/^MemTotal:/ {print $2; exit}' "${QMD_EMBED_MEMINFO:-/proc/meminfo}" 2>/dev/null || true)"
    fi
    case "$mem_kib" in ''|*[!0-9]*) mem_kib=0 ;; esac
    local gpu_note="no usable GPU"
    if [ -n "$vram" ]; then gpu_note="GPU has only ${vram} MiB VRAM"; fi
    if [ "$mem_kib" -ge "$MIN_RAM_KIB" ]; then
        printf 'query\t%s, %s MiB RAM: CPU query embedding only\n' "$gpu_note" "$((mem_kib / 1024))"
    else
        printf 'none\t%s, %s MiB RAM (below 4 GiB)\n' "$gpu_note" "$((mem_kib / 1024))"
    fi
}

maintenance_clear() {
    local db="$1" canonical marker
    canonical="$(python3 -I -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$db")" || return 4
    for marker in "${QMD_MAINTENANCE_MARKER:-${XDG_CACHE_HOME:-$HOME/.cache}/qmd/.maintenance.lock.marker}" \
        "$(dirname "$db")/.maintenance.marker" "$(dirname "$canonical")/.maintenance.marker"; do
        if [ -e "$marker" ] || [ -L "$marker" ]; then
            echo "ERR qmd-embed-model: maintenance active ($marker); retry after maintenance completes" >&2
            return 4
        fi
    done
}
need_sqlite() { command -v sqlite3 >/dev/null 2>&1 || die 4 "sqlite3 not on PATH; cannot read the index to verify its embed model"; }
index_models() {
    maintenance_clear "$1" || return $?
    local sql="SELECT DISTINCT model FROM content_vectors ORDER BY model;"
    if [ "${2:-}" = reembed ] || [ "${2:-}" = rw ]; then
        local abs_path="$1"
        case "$abs_path" in /*) ;; *) abs_path="$PWD/$abs_path" ;; esac
        local uri_path="${abs_path//%/%25}"
        uri_path="${uri_path//\?/%3F}"
        uri_path="${uri_path//\#/%23}"
        uri_path="${uri_path//$'\n'/%0A}"
        sqlite3 -init /dev/null "file://$uri_path?mode=rw" "$sql"
    else
        sqlite3 -readonly -init /dev/null "$1" "$sql" 2>/dev/null
    fi
}
index_dims() {
    maintenance_clear "$1" || return $?
    sqlite3 -readonly "$1" "SELECT sql FROM sqlite_master WHERE name='vectors_vec';" 2>/dev/null \
        | sed -n 's/.*float\[\([0-9]*\)\].*/\1/p'
}

compare_index() {
    local idx="$1" want="$2" models rc=0 m bad=""
    maintenance_clear "$idx" || return $?
    if [ ! -f "$idx" ]; then say "no index at $idx yet; nothing to compare"; return 0; fi
    need_sqlite
    models="$(index_models "$idx" "${3:-}")" || rc=$?
    if [ "$rc" -ne 0 ]; then
        printf 'ERR qmd-embed-model: could not read content_vectors from %s\n' "$idx" >&2
        return 4
    fi
    if [ -z "$models" ]; then say "index has no vectors yet; nothing to compare"; return 0; fi
    while IFS= read -r m; do
        if [ -n "$m" ] && [ "$m" != "$want" ]; then bad="$bad $m"; fi
    done <<<"$models"
    if [ -n "$bad" ]; then
        {
            echo "ERR qmd-embed-model: MODEL MISMATCH — the index was embedded with a model other than the configured one."
            echo "    configured : $want"
            # shellcheck disable=SC2086  # word-split the newline list on purpose
            echo "    index has  :$(printf ' %s' $models)"
            echo "    vector dims: $(index_dims "$idx")"
            echo "    Vector search on this index returns errors or garbage until they match."
            echo "    Fix: build a matching copy and swap it in (bash $HERE/qmd-embed-model.sh reembed, then swap),"
            echo "    or set the config back to the index's model (qmd-embed-model.sh set <model>)."
        } >&2
        return 3
    fi
    say "ok: index vectors match the configured model ($want)"
    return 0
}

daemon_running() {
    pgrep -f 'qmd(\.js)? (mcp|update|embed)' >/dev/null 2>&1
}

swap_lock_dir() { printf '%s/qmd/embed-swap.lock\n' "${XDG_CACHE_HOME:-$HOME/.cache}"; }

swap_lock_stale() {
    local pid
    pid="$(cat "$1/pid" 2>/dev/null)" || pid=""
    case "$pid" in
        ''|*[!0-9]*) [ -n "$(find "$1" -maxdepth 0 -mmin +1 2>/dev/null)" ] ;;
        *) ! kill -0 "$pid" 2>/dev/null ;;
    esac
}

claim_dir() {
    local rc=0
    mkdir "$1" 2>/dev/null || return 1
    ( set -C; { printf '%s\n' "$3" || exit 3; } > "$1/$2" ) 2>/dev/null || rc=$?
    [ "$rc" -ne 0 ] || return 0
    [ "$rc" -ne 3 ] || rm -f "$1/$2"
    rmdir "$1" 2>/dev/null
    return 1
}

serialized_stale_clear() {
    local d="$1"
    if [ -n "$(find "$d.reclaim" -maxdepth 0 -mmin +1 2>/dev/null)" ]; then
        find "$d.reclaim/pid" -mmin +1 -delete 2>/dev/null || true
        rmdir "$d.reclaim" 2>/dev/null || true
    fi
    claim_dir "$d.reclaim" pid "$$" || return 0
    if swap_lock_stale "$d"; then
        rm -rf "$d"
    fi
    rm -f "$d.reclaim/pid"
    rmdir "$d.reclaim" 2>/dev/null || true
    return 0
}

swap_lock_release() {
    local d
    d="$(swap_lock_dir)"
    [ "$(cat "$d/pid" 2>/dev/null)" = "$$" ] && rm -rf "$d"
    return 0
}

swap_lock_acquire() {
    local d
    d="$(swap_lock_dir)"
    mkdir -p "$(dirname "$d")" || die 5 "cannot create $(dirname "$d")"
    if ! claim_dir "$d" pid "$$"; then
        if swap_lock_stale "$d"; then
            warn "clearing a stale swap lock (holder $(cat "$d/pid" 2>/dev/null || echo unknown) is gone)"
            serialized_stale_clear "$d"
        fi
        claim_dir "$d" pid "$$" \
            || { [ -d "$d" ] || die 5 "could not take $d, and nobody holds it now: check that the disk has room, then try again"; false; } \
            || die 2 "another qmd-embed-model swap holds $d (pid $(cat "$d/pid" 2>/dev/null || echo unknown)); wait for it, or remove the directory if that pid is gone"
    fi
    printf '%s\n' swap >"$d/role"
    trap swap_lock_release EXIT
    say "swap in progress: do not start qmd by hand until the swap finishes"
}

cmd_capability() {
    local CAP_CLASS CAP_REASON
    IFS=$'\t' read -r CAP_CLASS CAP_REASON < <(capability)
    say "$CAP_CLASS ($CAP_REASON)"
}

cmd_set() {
    local name="" force=0 uri idx rc=0 m
    while [ $# -gt 0 ]; do
        case "$1" in
            --force) force=1; shift ;;
            gemma|qwen|remote) name="$1"; shift ;;
            *) die 1 "set: unknown arg '$1'" ;;
        esac
    done
    [ -n "$name" ] || die 1 "set needs a model: gemma, qwen or remote"
    uri="$(model_uri "$name")"
    if [ "$name" = qwen ]; then
        local CAP_CLASS CAP_REASON
        IFS=$'\t' read -r CAP_CLASS CAP_REASON < <(capability)
        case "$CAP_CLASS" in
            build) say "capability: build ($CAP_REASON)" ;;
            query) warn "capability: query only ($CAP_REASON). This host can SEARCH a Qwen index but should not BUILD one: CPU embedding of a whole corpus is slow (see docs/internals/qmd-embed-model.md for the measured cost). Choose gemma if local corpus embedding is too slow." ;;
            *)
                if [ "$force" -eq 1 ]; then warn "capability: none ($CAP_REASON); --force given, writing anyway"
                else die 2 "capability: none ($CAP_REASON). Qwen needs at least 4 GiB of RAM even to embed queries. Pass --force to override."; fi ;;
        esac
    fi
    idx="$(index_file)"
    maintenance_clear "$idx" || exit $?
    if [ -f "$idx" ]; then
        m=""
        if ! command -v sqlite3 >/dev/null 2>&1 || ! m="$(index_models "$idx")"; then
            if [ "$force" -eq 1 ]; then
                warn "cannot read the model of the index at $idx; --force given, writing anyway"
            else
                die 4 "cannot read the model of the index at $idx (sqlite3 missing, or not a qmd index), so a mismatch cannot be ruled out. Pass --force to write anyway."
            fi
        fi
        if [ -n "$m" ] && [ "$(printf '%s\n' "$m" | grep -vxF -- "$uri" | head -1)" != "" ]; then
            if [ "$force" -eq 1 ]; then
                warn "the index at $idx holds vectors from another model; it now MISMATCHES until a matching re-embedded copy is swapped in"
            else
                # shellcheck disable=SC2086  # word-split the newline list on purpose
                die 2 "the index at $idx holds vectors from another model ($(printf '%s ' $m)). Switching the config alone breaks vector search. Use reembed then swap (swap flips the config)."
            fi
        fi
    fi
    write_yml_embed "$(config_file)" "$uri" || rc=$?
    [ "$rc" -ne 2 ] || die 2 "the egress gate refused the config; $(config_file) is unchanged"
    [ "$rc" -eq 0 ] || die 5 "could not write $(config_file)"
    say "models.embed = $uri in $(config_file)"
}

cmd_check() {
    local idx=""
    while [ $# -gt 0 ]; do
        case "$1" in
            --index) [ $# -ge 2 ] || die 1 "--index needs a path"; idx="$2"; shift 2 ;;
            *) die 1 "check: unknown arg '$1'" ;;
        esac
    done
    [ -n "$idx" ] || idx="$(index_file)"
    local rc=0
    compare_index "$idx" "$(configured_model)" || rc=$?
    return "$rc"
}

QMD_BIN="" QMD_JS="" SCRATCH=""
run_qmd() {
    if [ -n "$QMD_JS" ]; then "$QMD_BIN" "$QMD_JS" "$@"; else "$QMD_BIN" "$@"; fi
}
resolve_qmd() {
    if [ -z "$QMD_BIN" ]; then
        # shellcheck source=../lib/qmd-bin.sh
        . "$HERE/../lib/qmd-bin.sh"
        local r=""
        r="$(qmd_pinned_invocation 2>/dev/null)" || die 2 "no usable qmd found; pass --qmd-bin"
        QMD_BIN="$(printf '%s\n' "$r" | sed -n 1p)"
        QMD_JS="$(printf '%s\n' "$r" | sed -n 2p)"
    fi
    [ -x "$QMD_BIN" ] || die 2 "qmd '$QMD_BIN' is not executable"
}

cmd_reembed() {
    local name="" copy="" live uri rc=0 out
    while [ $# -gt 0 ]; do
        case "$1" in
            --model) [ $# -ge 2 ] || die 1 "--model needs gemma or qwen"; name="$2"; shift 2 ;;
            --copy) [ $# -ge 2 ] || die 1 "--copy needs a path"; copy="$2"; shift 2 ;;
            --qmd-bin) [ $# -ge 2 ] || die 1 "--qmd-bin needs a path"; QMD_BIN="$2"; shift 2 ;;
            --qmd-js) [ $# -ge 2 ] || die 1 "--qmd-js needs a path"; QMD_JS="$2"; shift 2 ;;
            *) die 1 "reembed: unknown arg '$1'" ;;
        esac
    done
    [ -n "$name" ] || die 1 "reembed needs --model gemma|qwen|remote"
    uri="$(model_uri "$name")"
    live="$(index_file)"
    [ -f "$live" ] || die 5 "no live index at $live to copy"
    [ -n "$copy" ] || copy="$(dirname "$live")/index.reembed-$name.sqlite"
    case "$copy" in /*) : ;; *) die 1 "--copy must be an absolute path" ;; esac
    [ "$copy" != "$live" ] || die 2 "--copy is the live index; reembed never writes the live index"
    maintenance_clear "$live" && maintenance_clear "$copy" || exit $?
    need_sqlite
    local resume=0 reuse=0 models
    if [ -e "$copy" ]; then
        [ ! "$copy" -ef "$live" ] || die 2 "--copy is the same file as the live index (link); reembed never writes the live index"
        models="$(index_models "$copy" reembed)" || die 4 "cannot read $copy; leaving the copy in place"
        if [ -e "$copy.partial" ]; then
            reuse=1
            if [ "$models" = "$uri" ]; then
                resume=1
            else
                grep -Fxq -- "$uri" <<<"$models" || rc=$?
                case "$rc" in
                    0) die 2 "$copy holds both $name and other vectors; refusing to clear finished work" ;;
                    1) rc=0 ;;
                    *) die 4 "cannot check for $name vectors in $copy; leaving the copy in place" ;;
                esac
            fi
        elif [ -z "$models" ] || [ "$models" = "$uri" ]; then
            die 2 "$copy is a finished copy of an older live index; swap it in, or remove it to copy the current live index"
        else
            die 2 "$copy already exists and does not hold only $name vectors; remove it or pick another --copy"
        fi
    fi
    resolve_qmd

    if [ "$resume" -eq 1 ]; then
        say "[1/4] resuming the partial copy $copy (already holds only $name vectors)"
    elif [ "$reuse" -eq 1 ]; then
        say "[1/4] restarting the interrupted copy $copy (no $name vectors yet)"
    else
        say "[1/4] consistent copy of $live to $copy"
        maintenance_clear "$live" && maintenance_clear "$copy" || exit $?
        sqlite3 -readonly "$live" ".backup '$copy'" || { rm -f "$copy"; die 5 "sqlite3 .backup failed"; }
        ( set -C; : >"$copy.partial" ) 2>/dev/null || { rm -f "$copy"; die 2 "$copy.partial already exists or cannot be created; remove it and retry"; }
    fi

    SCRATCH="$(tmpdir)" || die 5 "tmpdir failed; cannot stage the qmd config copy"
    trap 'rm -rf "$SCRATCH"' EXIT
    local scratch="$SCRATCH"
    if [ -f "$(config_file)" ]; then
        cp "$(config_file)" "$scratch/index.yml" || die 2 "could not copy the qmd config to $scratch; nothing was re-embedded"
    fi
    write_yml_embed "$scratch/index.yml" "$uri" || die 2 "the egress gate refused the config copy; nothing was re-embedded"

    local force="--force"
    [ "$resume" -eq 1 ] && force=""
    say "[2/4] qmd embed ${force:+$force }on the copy with $uri (long: about 2 h for our corpus on a 4090)"
    # shellcheck disable=SC2086  # $force is empty or the single word --force
    INDEX_PATH="$copy" QMD_CONFIG_DIR="$scratch" run_qmd embed $force --timeout 0 --max-docs-per-batch 4096 || rc=$?
    [ "$rc" -eq 0 ] || die 5 "qmd embed failed on the copy (rc=$rc); the live index is untouched. Re-run the same command to resume from $copy (finished vectors are kept)."

    say "[3/4] completeness: a second embed pass must find nothing to do"
    out="$(INDEX_PATH="$copy" QMD_CONFIG_DIR="$scratch" run_qmd embed 2>&1)" || die 5 "completeness pass failed"
    grep -qF 'All content hashes already have embeddings' <<<"$out" \
        || die 5 "the copy is not fully embedded; second pass said: $(printf '%s' "$out" | tail -3)"

    say "[4/4] model check on the copy"
    rc=0
    compare_index "$copy" "$uri" reembed || rc=$?
    [ "$rc" -eq 0 ] || die 5 "the copy failed its model check"
    rm -f "$copy.partial"
    say "built $copy with $name. To switch this host: bash $HERE/qmd-embed-model.sh swap --copy $copy"
}

cmd_swap() {
    local copy="" live models uri cfg ts backup n
    while [ $# -gt 0 ]; do
        case "$1" in
            --copy) [ $# -ge 2 ] || die 1 "--copy needs a path"; copy="$2"; shift 2 ;;
            *) die 1 "swap: unknown arg '$1'" ;;
        esac
    done
    [ -n "$copy" ] || die 1 "swap needs --copy <re-embedded index>"
    [ ! -L "$copy" ] || die 2 "--copy must be a regular file, not a symlink"
    [ -f "$copy" ] || die 1 "no copy at $copy"
    live="$(index_file)"
    [ "$copy" != "$live" ] || die 1 "--copy is the live index"
    [ ! "$copy" -ef "$live" ] || die 2 "--copy is the same file as the live index"
    [ "$(cd "$(dirname "$copy")" && pwd -P)" = "$(cd "$(dirname "$live")" && pwd -P)" ] \
        || die 2 "the copy must sit in the live index's directory ($(dirname "$live")) so the swap is one atomic rename"
    maintenance_clear "$live" && maintenance_clear "$copy" || exit $?
    need_sqlite
    swap_lock_acquire
    if daemon_running; then
        die 2 "a qmd process (mcp daemon, update or embed) is running; it holds the live index open. Stop it first (qmd mcp stop, any MCP client, and wait out a scheduled reindex), then re-run swap"
    fi
    for s in "$live-wal" "$copy-wal"; do
        [ ! -s "$s" ] || die 2 "$s is not empty: a process still has that database open, or it was not closed cleanly. Run 'qmd status' once to checkpoint it, then retry"
    done
    python3 -I -c 'import os, sys
for p in sys.argv[1:]:
    w = os.path.realpath(p) + "-wal"
    if os.path.exists(w) and os.path.getsize(w) > 0:
        sys.exit(1)' "$live" "$copy" \
        || die 2 "canonical WAL for $live or $copy is not empty: a process still has that database open, or it was not closed cleanly. Run 'qmd status' once to checkpoint it, then retry"
    models="$(index_models "$copy" rw)" || die 4 "cannot read $copy"
    n="$(printf '%s\n' "$models" | grep -c . || true)"
    [ "$n" -eq 1 ] || die 2 "the copy must hold vectors from exactly one model (found $n)"
    uri="$models"

    ts="$(date +%Y%m%d-%H%M%S)"
    backup="$live.pre-swap-$ts"
    cfg="$(config_file)"
    if [ -f "$live" ]; then
        ln "$live" "$backup" 2>/dev/null || cp -p "$live" "$backup" || die 5 "could not keep a backup of the live index"
    fi
    if [ -f "$cfg" ]; then cp -p "$cfg" "$cfg.pre-swap-$ts"; fi
    if daemon_running; then # t13b-ok: read-only liveness check, starts nothing
        die 2 "a qmd process started during the swap; the live index is unchanged. Stop it and re-run swap"
    fi
    gate_cfg="$(mktemp "${TMPDIR:-/tmp}/qmd-swap-gate.XXXXXX")" || die 5 "mktemp failed; cannot stage the egress check"
    [ ! -f "$cfg" ] || cp "$cfg" "$gate_cfg" || { rm -f "$gate_cfg"; die 5 "could not stage the config for the egress check; nothing was changed"; }
    write_yml_embed "$gate_cfg" "$uri" "$copy" rw || { rm -f "$gate_cfg"; die 2 "the egress gate refused the config and database the swap would leave live; nothing was changed"; }
    rm -f "$gate_cfg"
    mv -f "$copy" "$live" || die 5 "the rename failed; the live index is unchanged (backup at $backup)"
    rm -f "$copy-wal" "$copy-shm" "$live-shm"
    if [ -n "${QMD_EMBED_SWAP_MID_HOOK:-}" ]; then bash -c "$QMD_EMBED_SWAP_MID_HOOK" || true; fi
    write_yml_embed "$cfg" "$uri" "" rw \
        || die 5 "the index was swapped but the config write failed. Roll back: mv -f '$backup' '$live' && cp -p '$cfg.pre-swap-$ts' '$cfg'"
    local rc=0
    compare_index "$live" "$uri" rw || rc=$?
    if [ "$rc" -ne 0 ]; then
        die 5 "post-swap check failed. Roll back: mv -f '$backup' '$live' && cp -p '$cfg.pre-swap-$ts' '$cfg'"
    fi
    say "swapped: $live now holds $uri; config updated. Backups: $backup, $cfg.pre-swap-$ts"
    say "restart the qmd daemon/MCP clients; delete the backup once searches look right"
}

[ $# -ge 1 ] || { usage >&2; exit 1; }
sub="$1"; shift
case "$sub" in
    capability) cmd_capability "$@" ;;
    set)        cmd_set "$@" ;;
    show)       configured_model ;;
    check)      cmd_check "$@" ;;
    reembed)    cmd_reembed "$@" ;;
    swap)       cmd_swap "$@" ;;
    -h|--help)  usage ;;
    *) usage >&2; exit 1 ;;
esac
