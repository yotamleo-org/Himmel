#!/usr/bin/env bash
# scripts/cr/write-verdicts.sh — classifier-sanctioned writer for the
# /pr-check runbook's branch-scoped verdict scratch files.
# Exit: 0 written, 2 usage, invalid line or unsafe branch (nothing written), 3 not inside a git repository.
set -uo pipefail
case "${BASH_SOURCE[0]}" in */*) _ah_d="${BASH_SOURCE[0]%/*}" ;; *) _ah_d=. ;; esac
. "$_ah_d/anchor-handoff.sh" || exit 2
case "${1:-}" in
-h|--help)
  cat <<'EOF'
write-verdicts.sh: write the branch's /pr-check verdict files under the git common dir.
Usage: write-verdicts.sh prior-blocking|aggregate|sweep [--branch <branch>] [--from-file <path>]
       write-verdicts.sh batch [--branch <branch>] [--from-file <path>] [--check]
Lines come from stdin or --from-file. prior-blocking and aggregate replace the file,
sweep appends. batch takes @prior-blocking, @aggregate and @sweep sections; --check
validates and writes nothing. --branch defaults to the current branch.
Verdict lines:  VERDICT [<id>] = agreed|disproved|conflict|unaddressed
                VERDICT [<id>] = deferred -> <TICKET>
Sweep lines:    SWEEP [<id>@<head>] class=<text> :: sites=<site>, <site>[, ...]
                SWEEP [<id>@<head>] class=<text> :: single-site search=<command>
One invalid line refuses the whole write; only its line number is reported.
Exit: 0 written, 2 usage, invalid line or unsafe branch (nothing written), 3 not in a git repository.
EOF
  exit 2 ;;
esac

mode="${1:-}"; shift || true
case "$mode" in
  prior-blocking|aggregate|sweep|batch) ;;
  *) echo "write-verdicts.sh: first arg must be prior-blocking|aggregate|sweep|batch (got '$mode')" >&2; exit 2 ;;
esac

branch=""
from_file=""
check_only=0
while [ $# -gt 0 ]; do case "$1" in
  --check) check_only=1; shift ;;
  --branch)
    [ $# -ge 2 ] || { echo "write-verdicts.sh: --branch requires a value" >&2; exit 2; }
    branch="$2"; shift 2 ;;
  --from-file)
    [ $# -ge 2 ] || { echo "write-verdicts.sh: --from-file requires a path" >&2; exit 2; }
    from_file="$2"; shift 2 ;;
  *) echo "write-verdicts.sh: unknown arg $1" >&2; exit 2 ;;
esac; done

if [ -n "$from_file" ]; then
  if [ -L "$from_file" ]; then
    echo "write-verdicts.sh: refusing to read through a symlink at $from_file" >&2; exit 2
  fi
  if [ ! -f "$from_file" ]; then
    echo "write-verdicts.sh: --from-file path does not exist or is not a regular file: $from_file" >&2; exit 2
  fi
  if [ ! -r "$from_file" ]; then
    echo "write-verdicts.sh: --from-file path is not readable: $from_file" >&2; exit 2
  fi
  exec < "$from_file"
fi

if [ "$mode" = batch ]; then
  case "${BASH_SOURCE[0]}" in */*) _bt_dir="${BASH_SOURCE[0]%/*}" ;; *) _bt_dir=. ;; esac
  _bt_self=$(cd "$_bt_dir" && pwd) || exit 2
  _bt_self="$_bt_self/${BASH_SOURCE[0]##*/}"
  _n=0; nr=0; _modes=(); _secs=()
  while IFS= read -r line || [ -n "$line" ]; do
    nr=$((nr + 1))
    case "$line" in
      @prior-blocking|@aggregate|@sweep)
        _n=$((_n + 1)); _modes[_n]="${line#@}"; _secs[_n]=""
        _k=1; while [ "$_k" -le "$nr" ]; do _secs[_n]="${_secs[_n]}"$'\n'; _k=$((_k + 1)); done
        continue ;;
      @*) echo "write-verdicts.sh: unknown section header at line $nr (want @prior-blocking, @aggregate or @sweep) — refusing the whole write" >&2; exit 2 ;;
    esac
    case "$line" in *[![:space:]]*) ;; *) [ "$_n" -eq 0 ] || _secs[_n]="${_secs[_n]}"$'\n'; continue ;; esac
    [ "$_n" -gt 0 ] || { echo "write-verdicts.sh: batch line $nr comes before any @prior-blocking, @aggregate or @sweep header — refusing the whole write" >&2; exit 2; }
    _secs[_n]="${_secs[_n]}$line"$'\n'
  done
  [ "$_n" -gt 0 ] || { echo "write-verdicts.sh: batch input holds no @prior-blocking, @aggregate or @sweep section — nothing written" >&2; exit 2; }
  [ -n "$branch" ] || branch=$(git branch --show-current) || branch=""
  [ -n "$branch" ] || { echo "write-verdicts.sh: cannot resolve the branch (detached HEAD?) — pass --branch explicitly." >&2; exit 2; }
  _bt_i=1
  while [ "$_bt_i" -le "$_n" ]; do
    bash "$_bt_self" "${_modes[_bt_i]}" ${branch:+--branch "$branch"} --check <<< "${_secs[_bt_i]}" || exit $?
    _bt_i=$((_bt_i + 1))
  done
  [ "$check_only" -eq 0 ] || exit 0
  _bt_i=1
  while [ "$_bt_i" -le "$_n" ]; do
    bash "$_bt_self" "${_modes[_bt_i]}" ${branch:+--branch "$branch"} <<< "${_secs[_bt_i]}" || exit $?
    _bt_i=$((_bt_i + 1))
  done
  exit 0
fi

git_dir=$(git rev-parse --git-common-dir 2>/dev/null) || git_dir=""
[ -n "$git_dir" ] || { echo "write-verdicts.sh: not a git repository (cannot resolve --git-common-dir) — refusing." >&2; exit 3; }

[ -n "$branch" ] || branch=$(git branch --show-current 2>/dev/null || true)
[ -n "$branch" ] || { echo "write-verdicts.sh: cannot resolve the branch (detached HEAD?) — pass --branch explicitly." >&2; exit 2; }

case "$branch" in
  /*|\\*) echo "write-verdicts.sh: --branch must not be an absolute path (got '$branch')" >&2; exit 2 ;;
  [A-Za-z]:*) echo "write-verdicts.sh: --branch must not be a drive-absolute path (got '$branch')" >&2; exit 2 ;;
esac
case "$branch" in
  *\\*) echo "write-verdicts.sh: --branch must not contain a backslash (got '$branch')" >&2; exit 2 ;;
esac
case "/$branch/" in
  */../*) echo "write-verdicts.sh: --branch must not contain a '..' path segment (got '$branch')" >&2; exit 2 ;;
esac

case "$mode" in
  prior-blocking) subdir="cr-prior-blocking" ;;
  aggregate)      subdir="cr-aggregate-verdicts" ;;
  sweep)          subdir="cr-class-sweeps" ;;
esac
target="$git_dir/$subdir/$branch"

verdict_re='^VERDICT \[[^]]+\] = (agreed|disproved|conflict|unaddressed)$'
deferred_re='^VERDICT \[[^]]+\] = deferred -> [A-Z][A-Z0-9]*-[0-9]+$'
pushback_re="^VERDICT \[[^]]+\] = pushback :: evidence=."
pushback_proof_re='[A-Za-z0-9_./-]+\.[A-Za-z0-9]+:[0-9]+|(^|[^A-Za-z0-9_.-])(Makefile|Dockerfile|Justfile|Rakefile|Gemfile):[0-9]+|(^|[^A-Za-z0-9_])cmd:[[:space:]]*([^[:space:]]*/[^[:space:]]*|[^[:space:]]+[[:space:]]+[^[:space:]]+)'
sweep_re='^SWEEP \[[^]@]+@[0-9a-f]{7,64}\] class=[^[:space:]].* :: (sites=[^,]*[^[:space:],][^,]*(,[^,]*[^[:space:],][^,]*)+|single-site search=[^[:space:]].*)$'

lines=""
nr=0
while IFS= read -r line || [ -n "$line" ]; do
  nr=$((nr + 1))
  trimmed="$line"
  case "$trimmed" in *[![:space:]]*) ;; *) continue ;; esac
  if [ "$mode" = sweep ]; then
    if ! grep -qE "$sweep_re" <<< "$line"; then
      echo "write-verdicts.sh: malformed sweep line at line $nr (want 'SWEEP [<id>@<head>] class=<text> :: sites=<site>, <site>[, ...]' or 'SWEEP [<id>@<head>] class=<text> :: single-site search=<command>') — refusing the whole write" >&2
      exit 2
    fi
  elif ! grep -qE "$verdict_re" <<< "$line" && ! grep -qE "$deferred_re" <<< "$line" && ! { grep -qE "$pushback_re" <<< "$line" && grep -qE "$pushback_proof_re" <<< " ${line#*:: evidence=}"; }; then
    echo "write-verdicts.sh: malformed verdict line at line $nr (want 'VERDICT [<id>] = agreed|disproved|conflict|unaddressed', 'VERDICT [<id>] = deferred -> <TICKET>' or 'VERDICT [<id>] = pushback :: evidence=<text with file:line or cmd: <command>>') — refusing the whole write" >&2
    exit 2
  fi
  lines="$lines$line"$'\n'
done

_walk="$git_dir/$subdir"
_rel="$branch"
while :; do
  if [ -L "$_walk" ]; then
    echo "write-verdicts.sh: refusing to write through a symlinked path component at $_walk" >&2
    exit 2
  fi
  [ -n "$_rel" ] || break
  case "$_rel" in
    */*) _walk="$_walk/${_rel%%/*}"; _rel="${_rel#*/}" ;;
    *)   _walk="$_walk/$_rel"; _rel="" ;;
  esac
done
if [ -L "$target" ]; then
  echo "write-verdicts.sh: refusing to write through a symlink at $target" >&2
  exit 2
fi

case "${BASH_SOURCE[0]}" in */*) _sw_dir="${BASH_SOURCE[0]%/*}" ;; *) _sw_dir=. ;; esac
_sw_dir=$(cd "$_sw_dir" 2>/dev/null && pwd) || _sw_dir=""
if [ "$mode" = sweep ] && [ -n "$lines" ] && [ -n "$_sw_dir" ] && [ -f "$_sw_dir/clear-review-marker.sh" ]; then
  _sw_tmp=$(mktemp "${TMPDIR:-/tmp}/write-verdicts-sweep.XXXXXX") || _sw_tmp=""
  if [ -n "$_sw_tmp" ]; then
    printf '%s' "$lines" > "$_sw_tmp"
    _sw_out=$(bash "$_sw_dir/clear-review-marker.sh" --check-sweeps "$_sw_tmp" "$branch" 2>&1); _sw_rc=$?
    rm -f "$_sw_tmp"
    if [ "$_sw_rc" -eq 14 ]; then
      echo "write-verdicts.sh: the gate would refuse a sweep record — refusing the whole write: ${_sw_out#*the gate would refuse: }" >&2
      exit 2
    fi
  fi
fi

[ "$check_only" -eq 0 ] || exit 0

mkdir -p "$(dirname "$target")"
if [ "$mode" = sweep ]; then
  printf '%s' "$lines" >> "$target"
else
  printf '%s' "$lines" > "$target"
fi

if [ "$mode" = aggregate ] && [ -n "$lines" ]; then
  _agreed_ids=$(printf '%s' "$lines" | sed -n 's/^VERDICT \[\([^]]*\)\] = agreed$/\1/p')
  if [ -n "$_agreed_ids" ]; then
    _owed=$(LEDGER="$git_dir/cr-critic-scores.jsonl" SWEEPS="$git_dir/cr-class-sweeps/$branch" BRANCH="$branch" IDS="$_agreed_ids" node -e '
      const fs = require("fs"), e = process.env;
      const read = (p) => { try { return fs.readFileSync(p, "utf8").split("\n").filter(Boolean); } catch (_) { return []; } };
      const ids = new Set(e.IDS.split("\n").filter((i) => i !== "" && !i.includes("@")));
      const latest = new Map();
      for (const l of read(e.LEDGER)) {
        let r; try { r = JSON.parse(l); } catch (_) { continue; }
        if (r && r.kind === "finding" && r.branch === e.BRANCH && ids.has(r.finding_id) && /^[0-9a-f]{7,64}$/.test(String(r.head || ""))) latest.set(r.finding_id, r);
      }
      const swept = read(e.SWEEPS).map((l) => /^SWEEP \[([^\]@]+)@([0-9a-f]{7,64})\]/.exec(l)).filter(Boolean);
      for (const [id, r] of latest) {
        if (swept.some((s) => s[1] === id && (s[2].startsWith(r.head) || r.head.startsWith(s[2])))) continue;
        console.log("  SWEEP [" + id + "@" + r.head + "] class=<the class> :: sites=" + (r.file ? r.file + (r.line ? ":" + r.line : "") : "<path>") + ", <path>");
      }' 2>/dev/null) || _owed=""
    if [ -n "$_owed" ]; then
      echo "write-verdicts.sh: agreed finding(s) still owe a variant-sweep record, and clear-review-marker.sh gate 4d refuses the clear without one. Sweep each finding's whole class across the tree, then record it at the finding's own head (the first site is the finding's own file; add the others you checked):" >&2
      printf '%s\n' "$_owed" >&2
      echo "  Write those lines to a file, then: bash scripts/cr/write-verdicts.sh sweep --branch '$branch' --from-file <path>" >&2
    fi
  fi
fi

if [ -n "${_sw_dir:-}" ] && [ -f "$_sw_dir/../lib/cr-first-release.sh" ]; then
  # shellcheck source=../lib/timeout-bin.sh
  . "$_sw_dir/../lib/timeout-bin.sh" 2>/dev/null
  ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" 60} bash "$_sw_dir/../lib/cr-first-release.sh" >&2 || true
fi
