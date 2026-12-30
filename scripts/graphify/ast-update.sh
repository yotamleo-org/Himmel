#!/usr/bin/env bash
# ast-update.sh — serialize the hourly free structural
# (AST) graphify refresh against refresh-graph-map.sh's per-out-dir promote
# lock.
#
# WHY: the hourly structural cadence worker used to fire bare `graphify update
# <corpus> --force` directly, writing straight into <corpus>/graphify-out --
# the SAME directory the weekly semantic worker writes through
# refresh-graph-map.sh, which guards that directory with an exclusive
# mkdir-based promote lock. The AST worker bypassed that lock entirely, and the
# schedules overlap by construction (luna semantic fires Sunday 13:00, luna
# AST fires :05 past every hour, landing inside a still-running semantic
# refresh at 13:05 Sunday) -- distinct scheduler tasks are not otherwise
# serialized, so last-writer-wins could discard the freshly-built semantic
# layer. This wrapper takes the SAME lock, protocol-compatibly, before
# touching graphify-out.
#
# PROTOCOL: mirrors refresh-graph-map.sh's _promote_lock_acquire/_release
# EXACTLY (same $OUT_DIR/.promote.lock SHAPE, same mkdir-is-the-atomic-arbiter,
# same owner token file, same "acquired" epoch stamp) so the two sides
# interoperate. Read refresh-graph-map.sh's _promote_lock_acquire header
# before touching this file -- duplication of that protocol here (rather than
# a shared lib) is an accepted, documented cost (see commit body); refresh-
# graph-map.sh itself is NOT modified.
#
# OUT_DIR resolution honours GRAPHIFY_OUT (graphify/paths.py: GRAPHIFY_OUT =
# os.environ.get("GRAPHIFY_OUT", "graphify-out"), read by graphify itself at
# import time) exactly the way `graphify update <corpus-root>` resolves its
# OWN output dir (watch.py: out = watch_path / GRAPHIFY_OUT) -- a relative
# name joins under corpus-root, an absolute path is used as-is (Python's `/`
# join semantics on an absolute rhs discard the lhs entirely; mirrored below
# with a bash case). A lock taken on a hardcoded <corpus-root>/graphify-out
# when GRAPHIFY_OUT points elsewhere would guard a directory nobody is
# writing to -- false serialization, worse than none because it LOOKS
# correct. refresh-graph-map.sh resolves the same GRAPHIFY_OUT for
# its OUT_DIR, promote lock and corpus exclusion. One asymmetry remains by
# design -- it accepts only the RELATIVE form and refuses an ABSOLUTE
# GRAPHIFY_OUT outright, because it extracts into a scratch copy and
# promotes, and an absolute out dir would bypass both. So under an absolute
# override the semantic worker does not run at all rather than writing a
# directory this one is not locking; see that script's OUT_DIR block.
#
# POLICY DIFFERENCE from refresh-graph-map.sh's acquire: SKIP-not-wait. The
# semantic side does a bounded spin (default 120s) because a stuck reader is
# worth waiting out; the hourly structural worker is cheap (seconds) and fires
# again in 60 minutes, so waiting buys nothing and risks stacking hourly runs
# behind a long semantic extraction. Up to three mkdir attempts, retried only
# while the lock dir is ABSENT (a retry there distinguishes "the
# holder released in the window" from a real path failure; a lock that is
# actually present is never waited on): held -> skip
# LOUDLY (distinct exit 4, never exit 0 -- a skip that reads as success is
# the exact failure mode this lock exists to eliminate); free -> acquire,
# stamp, run, release on ANY exit (owner-tokened, so a takeover by the
# semantic side while we're gone is never clobbered by our own release).
#
# INCREMENTAL BY DEFAULT, one --force run per 24 h per corpus: --force turns off
# graphify's incremental mode (watch.py: incremental only when not force), so a
# forced run walks the whole corpus, and graphify never AST-caches JS/TS
# (extract.py _JS_CACHE_BYPASS_SUFFIXES), which is ~1,300 re-extractions on
# himmel. Without it only the files that differ from the manifest are extracted.
#
# Usage: ast-update.sh <corpus-root>
#
# Exit: 0 ok (graphify update ran and succeeded); 1 usage error; 2 lock
#   housekeeping failure (owner token could not be written); 3 FAILED -- a
#   genuine filesystem error acquiring or stamping the lock (CORPUS_ROOT does
#   not exist or is not a directory, OUT_DIR could not be created, the lock
#   mkdir failed AND a probe directory could not be created in OUT_DIR either
#   -- permissions, a bad GRAPHIFY_OUT path, a read-only mount, etc; a lock
#   that merely came and went during acquire is contention and reports 4 -- or the
#   mandatory "acquired" stamp could not be written, in which case the lock
#   is released before exiting); 4 SKIPPED --
#   promote lock held by a concurrent (semantic) refresh, nothing run this
#   time (skip-not-wait; retried automatically on this corpus's next scheduled
#   structural run -- hourly for himmel, DAILY for luna, so
#   this wrapper must not promise an hour); 5 FAILED --
#   `graphify update` itself ran and exited non-zero (its real exit code is
#   logged to stderr, NEVER reused as this script's own exit status, and the
#   graph it failed on is kept as graph.refused.<UTC>.json, newest three), or the
#   graphify or `nice` executable is missing from PATH, or graph.json could not be snapshotted or its size recorded,
#   have its restored semantic nodes set aside before the rebuild, or get them
#   back after it, or the snapshot left by an interrupted rebuild could not be
#   restored (that snapshot is kept, and every later run exits 5 until it
#   restores). Exit 3
#   is deliberately DISTINCT from exit 4: a real filesystem failure must
#   never be reported as the benign "lock held, retry next run" skip -- that
#   is the exact false-benign failure class this lock exists to eliminate.
#   Exit 5 exists for
#   the SAME reason on the other side of the call: `graphify update` can
#   itself exit 4 (or any other code) for reasons of its own, and propagating
#   that unchanged would let a genuine graphify failure masquerade as this
#   script's benign lock-skip -- so ANY non-zero graphify exit is remapped to
#   the fixed sentinel 5 here, never propagated as-is. Exit 4 mirrors
#   graph-refresh.sh's exit-4-means-skipped convention.
set -euo pipefail

CORPUS_ROOT="${1:-}"
if [ -z "$CORPUS_ROOT" ]; then
  echo "usage: ast-update.sh <corpus-root>" >&2
  exit 1
fi

if [ ! -d "$CORPUS_ROOT" ]; then
  echo "ast-update: FAILED -- CORPUS_ROOT=$CORPUS_ROOT does not exist (or is not a directory) -- this is a real filesystem failure, NOT a lock-held skip; exiting 3, not 4" >&2
  exit 3
fi

_graphify_out_name="${GRAPHIFY_OUT-graphify-out}"
if [ -z "$_graphify_out_name" ]; then
  echo "ast-update: FAILED -- GRAPHIFY_OUT is set but EMPTY, which would resolve the out dir to the corpus root itself and write graph artifacts into the source tree. Unset it, or set a directory name. Exiting 3, not 4" >&2
  exit 3
fi
case "$_graphify_out_name" in
  /*|[A-Za-z]:[/\\]*) OUT_DIR="$_graphify_out_name" ;;
  *)
    case "$_graphify_out_name" in
      [!A-Za-z0-9]*|*[!A-Za-z0-9._-]*)
        echo "ast-update: FAILED -- a relative GRAPHIFY_OUT must be a single directory name matching [A-Za-z0-9][A-Za-z0-9._-]* (got '$_graphify_out_name'); refresh-graph-map.sh applies the same rule, and a multi-segment or dot-dot value would put the two cadence workers on different directories. Exiting 3, not 4" >&2
        exit 3 ;;
    esac
    OUT_DIR="$CORPUS_ROOT/$_graphify_out_name" ;;
esac
if [ "$OUT_DIR" != "$CORPUS_ROOT/graphify-out" ] && [ -L "$OUT_DIR" ]; then
  echo "ast-update: FAILED -- GRAPHIFY_OUT is overridden to '$GRAPHIFY_OUT' and $OUT_DIR is a SYMLINK, which would place the graph write outside the directory named. Point it at a real directory. Exiting 3, not 4" >&2
  exit 3
fi
if [ "$OUT_DIR" != "$CORPUS_ROOT/graphify-out" ] && [ -d "$OUT_DIR" ]; then
  _out_is_graphify=0
  for _marker in "$OUT_DIR"/.graphify_* "$OUT_DIR"/.promote* \
                 "$OUT_DIR"/.cache.previous.*; do
    if [ -e "$_marker" ]; then _out_is_graphify=1; break; fi
  done
  if ! _out_listing=$(ls -A "$OUT_DIR" 2>/dev/null); then
    echo "ast-update: FAILED -- $OUT_DIR exists but could not be listed (permissions?), so its contents cannot be checked before writing graph artifacts into it. Exiting 3, not 4" >&2
    exit 3
  fi
  if [ "$_out_is_graphify" -eq 0 ] && [ -n "$_out_listing" ]; then
    echo "ast-update: FAILED -- GRAPHIFY_OUT is overridden to '$GRAPHIFY_OUT' and $OUT_DIR is a non-empty directory carrying none of graphify's control files, so it is source content, not a graph output. Refusing to write graph artifacts into it. Exiting 3, not 4" >&2
    exit 3
  fi
fi

PROMOTE_LOCK="$OUT_DIR/.promote.lock"
PROMOTE_LOCK_HELD=0
PROMOTE_LOCK_TOKEN=""
_gout=""

# shellcheck disable=SC2329,SC2317  # invoked indirectly via `trap ... EXIT` below; shellcheck's reachability check misses it (whole function + its body) once an early exit precedes the script's end
_promote_lock_release() {
  local cur=""
  [ -z "${_gout:-}" ] || rm -f "$_gout"
  if [ "$PROMOTE_LOCK_HELD" -eq 1 ]; then
    PROMOTE_LOCK_HELD=0
    [ -z "${PROMOTE_HEARTBEAT_PID:-}" ] || kill "$PROMOTE_HEARTBEAT_PID" 2>/dev/null || true
    [ -d "$PROMOTE_LOCK" ] || return 0
    cur=$(cat "$PROMOTE_LOCK/owner" 2>/dev/null) || cur=""
    if [ "$cur" != "$PROMOTE_LOCK_TOKEN" ]; then
      echo "ast-update: WARN promote lock $PROMOTE_LOCK was taken over by another refresh while we held it (owner token mismatch) -- not releasing the successor's lock" >&2
      return 0
    fi
    rm -rf "$PROMOTE_LOCK" 2>/dev/null || true
  fi
}
trap '_promote_lock_release' EXIT

_door_rc=0
bash "$(dirname "${BASH_SOURCE[0]}")/../lib/test-run-guard" check ast-update "$OUT_DIR" || _door_rc=$?
[ "$_door_rc" -ne 77 ] || exit 77
if ! _out_err=$(mkdir -p "$OUT_DIR" 2>&1 1>/dev/null); then
  echo "ast-update: FAILED to create OUT_DIR=$OUT_DIR (resolved from GRAPHIFY_OUT=${GRAPHIFY_OUT:-<default: graphify-out>}) -- $_out_err -- this is a real filesystem failure, NOT a lock-held skip; exiting 3, not 4" >&2
  exit 3
fi

_lock_acquired=0
for _lock_try in 1 2 3; do
  # prim-ok: shared owner-token directory protocol with semantic refresh; with_lock would neither interoperate nor preserve skip-not-wait.
  if _lock_err=$(mkdir "$PROMOTE_LOCK" 2>&1 1>/dev/null); then
    _lock_acquired=1
    break
  fi
  if [ -d "$PROMOTE_LOCK" ]; then break; fi
done
if [ "$_lock_acquired" -eq 0 ]; then
  if [ -L "$PROMOTE_LOCK" ]; then
    echo "ast-update: FAILED -- $PROMOTE_LOCK is a SYMLINK, but this lock is only ever acquired as a real directory (mkdir), so it can never be acquired here; this is a permanent conflict, NOT a lock-held skip. Remove it. Exiting 3, not 4" >&2
    exit 3
  fi
  if [ -d "$PROMOTE_LOCK" ]; then
    echo "ast-update: structural refresh SKIPPED -- promote lock $PROMOTE_LOCK held by a semantic refresh (skip-not-wait; retried on this corpus's next scheduled structural run)" >&2
    exit 4
  fi
  if [ -e "$PROMOTE_LOCK" ] && [ ! -d "$PROMOTE_LOCK" ]; then
    echo "ast-update: FAILED -- $PROMOTE_LOCK exists but is NOT a directory, so the lock can never be acquired; this is a permanent filesystem conflict, NOT a lock-held skip. Remove it. Exiting 3, not 4" >&2
    exit 3
  fi
  _lock_probe="$PROMOTE_LOCK.probe.$$-$RANDOM"
  # prim-ok: this probes directory writability, not lock ownership; with_lock cannot distinguish the filesystem failure.
  if mkdir "$_lock_probe" 2>/dev/null; then
    rmdir "$_lock_probe" 2>/dev/null || true
    echo "ast-update: structural refresh SKIPPED -- promote lock $PROMOTE_LOCK was contended and released repeatedly during acquire (the out dir is writable, so this is contention, not a filesystem failure); retried on this corpus's next scheduled structural run" >&2
    exit 4
  fi
  echo "ast-update: FAILED to acquire promote lock $PROMOTE_LOCK -- $_lock_err -- the out dir rejects directory creation, so this is a real filesystem failure, NOT a lock-held skip; exiting 3, not 4" >&2
  exit 3
fi

PROMOTE_LOCK_TOKEN="$$-$RANDOM"
if ! printf '%s\n' "$PROMOTE_LOCK_TOKEN" > "$PROMOTE_LOCK/owner" 2>/dev/null; then
  rm -rf "$PROMOTE_LOCK" 2>/dev/null || true
  echo "ast-update: promote lock acquired but its owner token could not be written ($PROMOTE_LOCK/owner) -- released again, nothing run" >&2
  exit 2
fi
if ! _stamp_err=$( { date -u +%s > "$PROMOTE_LOCK/acquired"; } 2>&1 1>/dev/null ); then
  rm -rf "$PROMOTE_LOCK" 2>/dev/null || true
  echo "ast-update: FAILED to write acquired stamp ($PROMOTE_LOCK/acquired) -- $_stamp_err -- this is a real filesystem failure, NOT a lock-held skip; exiting 3, not 4" >&2
  exit 3
fi
PROMOTE_LOCK_HELD=1

_hb_secs="${GRAPHIFY_PROMOTE_LOCK_HEARTBEAT_SECONDS:-60}"
case "$_hb_secs" in ''|*[!0-9]*) _hb_secs=60 ;; esac
[ "$((10#$_hb_secs))" -gt 0 ] || _hb_secs=60
_hb_parent=$$
(
  while kill -0 "$_hb_parent" 2>/dev/null; do
    sleep "$_hb_secs"
    [ "$(cat "$PROMOTE_LOCK/owner" 2>/dev/null)" = "$PROMOTE_LOCK_TOKEN" ] || exit 0
    { date -u +%s > "$PROMOTE_LOCK/heartbeat.tmp" && mv -f "$PROMOTE_LOCK/heartbeat.tmp" "$PROMOTE_LOCK/heartbeat"; } 2>/dev/null || true
  done
) >/dev/null 2>&1 &
PROMOTE_HEARTBEAT_PID=$!

export GRAPHIFY_NO_AUTO_REFRESH=1
_caller_executable() {
  local path
  path=$(type -P "$1") || return 1
  case "$path" in
    /*|[A-Za-z]:[/\\]*) printf '%s\n' "$path" ;;
    *) printf '%s/%s\n' "$PWD" "$path" ;;
  esac
}

if ! _graphify_bin=$(_caller_executable graphify); then
  echo "ast-update: FAILED -- graphify executable is missing from PATH; exiting 5" >&2
  exit 5
fi
if ! _nice_bin=$(_caller_executable nice); then
  echo "ast-update: FAILED -- nice executable is missing from PATH; exiting 5" >&2
  exit 5
fi

_pre_ast="$OUT_DIR/.graph.pre-ast.json"
if [ -f "$_pre_ast" ] \
   && ! python3 "$(dirname "${BASH_SOURCE[0]}")/semantic-merge.py" restore --out "$OUT_DIR" --before "$_pre_ast" --root "$CORPUS_ROOT"; then
  echo "ast-update: FAILED -- a snapshot left by an interrupted rebuild could not be restored into $OUT_DIR/graph.json; it is kept at $_pre_ast, nothing run. Exiting 5" >&2
  exit 5
fi
rm -f "$_pre_ast" "$_pre_ast.tmp"
if [ -f "$OUT_DIR/graph.json" ] && ! { cp "$OUT_DIR/graph.json" "$_pre_ast.tmp" 2>/dev/null && mv -f "$_pre_ast.tmp" "$_pre_ast" 2>/dev/null; }; then
  rm -f "$_pre_ast.tmp"
  echo "ast-update: FAILED -- could not snapshot $OUT_DIR/graph.json before the rebuild (unreadable or disk full), so the semantic nodes it would drop could not be restored; nothing run. Exiting 5" >&2
  exit 5
fi
_size_skip=""
if [ -f "$_pre_ast" ]; then
  _size_rc=0
  python3 "$(dirname "${BASH_SOURCE[0]}")/graph-size.py" record "$OUT_DIR" --raise-only >&2 || _size_rc=$?
  if [ "$_size_rc" -eq 3 ]; then
    _size_skip=1
    echo "ast-update: WARN $OUT_DIR/graph.json has no readable node count; this run records no size" >&2
  elif [ "$_size_rc" -ne 0 ]; then
    rm -f "$_pre_ast"
    echo "ast-update: FAILED -- could not record the graph size in $OUT_DIR before the rebuild; nothing run. Exiting 5" >&2
    exit 5
  fi
fi
if [ -f "$_pre_ast" ] \
   && ! python3 "$(dirname "${BASH_SOURCE[0]}")/semantic-merge.py" unrestore --out "$OUT_DIR"; then
  _put_back="graph.json left as it was"
  mv -f "$_pre_ast" "$OUT_DIR/graph.json" 2>/dev/null || _put_back="the pre-rebuild graph.json could not be put back and is kept at $_pre_ast"
  echo "ast-update: FAILED -- could not set aside the restored semantic nodes before the rebuild; $_put_back, nothing run. Exiting 5" >&2
  exit 5
fi
_workers="${GRAPHIFY_MAX_WORKERS:-8}"
case "$_workers" in *[!0-9]*) _workers=8 ;; esac
[ "$((10#$_workers))" -ge 1 ] && [ "$((10#$_workers))" -le 8 ] || _workers=8
export GRAPHIFY_MAX_WORKERS="$_workers"
_nice_now=$(ps -o nice= -p $$ 2>/dev/null | tr -d ' ') || _nice_now=""
[[ "$_nice_now" =~ ^-?[0-9]+$ ]] || _nice_now=0
_nice_by=$((15 - _nice_now))
[ "$_nice_by" -gt 0 ] || _nice_by=0
_lowprio=("$_nice_bin" -n "$_nice_by")
if _ionice_bin=$(_caller_executable ionice); then
  _lowprio=("$_ionice_bin" -t -c 3 "${_lowprio[@]}")
fi

_forced_stamp="$OUT_DIR/.ast-forced-at"
_now=$(date -u +%s)
_last_forced=$(cat "$_forced_stamp" 2>/dev/null) || _last_forced=""
case "$_last_forced" in ''|*[!0-9]*) _last_forced=0 ;; esac
_force_args=()
[ "$((_now - 10#$_last_forced))" -lt 86400 ] || _force_args=(--force)
_gout=$(mktemp "${TMPDIR:-$OUT_DIR}/ast-update-out.XXXXXX") || { echo "ast-update: FAILED -- could not create a temp file for graphify's output; nothing run. Exiting 5" >&2; exit 5; }
set +e
(
  CDPATH='' cd -- "$CORPUS_ROOT/" &&
    "${_lowprio[@]}" "$_graphify_bin" update "$PWD" ${_force_args[@]+"${_force_args[@]}"}
) > "$_gout"
_graphify_rc=$?
set -e
cat "$_gout" || true
_extract="null"; _changed="null"; _scanned="null"; _reason="null"
if grep -qF 'JS/TS resolution inputs changed' "$_gout"; then
  _reason='"js-resolution-inputs"'
fi
_cache=$(sed -En 's/.*AST cache: [0-9]+\/([0-9]+) files served from cache .*; ([0-9]+) to extract.*/\2 \1/p' "$_gout" | tail -n 1)
if _inc=$(sed -En 's/.*Incremental: re-extracting ([0-9]+) of ([0-9]+) scanned.*/\1 \2/p' "$_gout" | tail -n 1) && [ -n "$_inc" ]; then
  _extract="${_inc% *}"; _changed="$_extract"; _scanned="${_inc#* }"
elif _inc=$(sed -En 's/.*Incremental: none of the ([0-9]+) scanned.*/\1/p' "$_gout" | tail -n 1) && [ -n "$_inc" ]; then
  _extract=0; _changed=0; _scanned="$_inc"
elif grep -qF '[graphify watch] No relevant changes; graphify-out left untouched.' "$_gout"; then
  _extract=0; _changed=0
elif [ -n "$_cache" ]; then
  _inc="$_cache"
  _extract="${_inc% *}"; _changed="$_extract"; _scanned="${_inc#* }"
fi
_read="${_cache% *}"
if [ -z "$_read" ]; then
  if [ "$_extract" = 0 ]; then _read=0; else _read="null"; fi
fi
rm -f "$_gout"
printf '{"ts":"%s","rc":%s,"forced":%s,"extract":%s,"changed":%s,"scanned":%s,"read":%s,"reason":%s}\n' \
  "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$_graphify_rc" "$([ "${#_force_args[@]}" -gt 0 ] && echo true || echo false)" \
  "$_extract" "$_changed" "$_scanned" "$_read" "$_reason" >> "$OUT_DIR/ast-update-runs.jsonl" 2>/dev/null \
  || echo "ast-update: WARN could not append to $OUT_DIR/ast-update-runs.jsonl" >&2
if [ -f "$_pre_ast" ]; then
  _kept="$OUT_DIR/graph.pre-ast.kept.json"
  if [ "$_graphify_rc" -eq 0 ] && [ -f "$OUT_DIR/graph.json" ] \
     && ! python3 "$(dirname "${BASH_SOURCE[0]}")/semantic-merge.py" restore --out "$OUT_DIR" --before "$_pre_ast" --root "$CORPUS_ROOT" --rebuilt; then
    mv -f "$_pre_ast" "$_kept" 2>/dev/null || _kept="$_pre_ast"
    echo "ast-update: FAILED -- graphify update succeeded but restoring the semantic nodes it dropped failed (see above); the graph may have lost semantic nodes. The pre-rebuild graph is kept at $_kept. Exiting 5" >&2
    exit 5
  fi
  if [ "$_graphify_rc" -ne 0 ]; then
    _refused="$OUT_DIR/graph.refused.$(date -u +%Y%m%dT%H%M%SZ).json"
    if cp "$_pre_ast" "$_refused" 2>/dev/null; then
      echo "ast-update: kept the graph graphify failed on at $_refused" >&2
      _refused_all=("$OUT_DIR"/graph.refused.*.json)
      [ "${#_refused_all[@]}" -le 3 ] || rm -f -- "${_refused_all[@]:0:${#_refused_all[@]}-3}"
    else
      rm -f "$_refused"
      echo "ast-update: WARN could not keep a copy of the graph graphify failed on at $_refused" >&2
    fi
    if mv -f "$_pre_ast" "$OUT_DIR/graph.json" 2>/dev/null; then
      echo "ast-update: graphify update failed; put the pre-rebuild graph.json back" >&2
    else
      mv -f "$_pre_ast" "$_kept" 2>/dev/null || _kept="$_pre_ast"
      echo "ast-update: graphify update failed and the pre-rebuild graph.json could not be put back; it is kept at $_kept" >&2
    fi
  elif [ -f "$_pre_ast" ]; then
    rm -f "$_pre_ast"
  fi
fi
if [ "$_graphify_rc" -eq 0 ] && [ -f "$OUT_DIR/graph.json" ]; then
  python3 "$(dirname "${BASH_SOURCE[0]}")/harden-graph.py" --out "$OUT_DIR" --root "$CORPUS_ROOT" >&2 \
    || echo "ast-update: WARN harden-graph.py failed; the rebuilt graph stands, the next refresh re-hardens it" >&2
  [ -n "$_size_skip" ] \
    || python3 "$(dirname "${BASH_SOURCE[0]}")/graph-size.py" record "$OUT_DIR" --keep-floor >&2 \
    || echo "ast-update: WARN could not record the graph size in $OUT_DIR" >&2
  python3 -I "$(dirname "${BASH_SOURCE[0]}")/map-index.py" start "$OUT_DIR/graph.json" "$(command -v "$_graphify_bin")" \
    || echo "ast-update: WARN could not start the explain index; the first explain starts it" >&2
fi
if [ "$_graphify_rc" -eq 0 ]; then
  if [ "${#_force_args[@]}" -gt 0 ] && [ -d "$OUT_DIR" ]; then
    printf '%s\n' "$_now" > "$_forced_stamp" || echo "ast-update: WARN could not write $_forced_stamp; the next run forces again" >&2
  fi
  exit 0
fi
echo "ast-update: FAILED -- graphify update exited $_graphify_rc -- reporting as exit 5, not $_graphify_rc, so a real graphify failure can never masquerade as this script's reserved exit 3 (fs failure) or exit 4 (benign lock-skip)" >&2
exit 5
