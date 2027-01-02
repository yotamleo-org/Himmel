#!/usr/bin/env bash
# pr-range lint -- the PR-path lint for CI's lint job.
#
# `pre-commit run shellcheck --all-files` is one serial ~9 min shellcheck (the
# hook is require_serial) and cannot be sharded: shellcheck resolves `source`
# across the files of ONE invocation, so SC2034 "unused" verdicts depend on the
# input set. So a PR lints the files it changed PLUS their source-graph
# neighbours — files that source/`.` a changed (or deleted) file, and files a
# changed file sources — through the SAME hook (its `types` and `exclude` still
# apply to --files). "Changed" is the PR's own diff against its merge base, and the
# selected set is binned by forward source closure and linted in parallel
# (sweep_all), with selection and lint timings printed.
#
# Fail-safe direction: when in doubt, lint everything (--all-files) if
#   - the diff cannot be computed or a neighbour lookup errors,
#   - a changed shell file has a variable-glued source name ("${D}x.sh") or a source line naming
#     a tracked shell file without a .sh/.bash name (dynamic, uncertain); a changed non-shell
#     file is not scanned for forward edges, and a line naming no .sh/.bash adds no edge,
#   - a .shellcheckrc/shellcheckrc at ANY depth, the shellcheck hook block or a top-level
#     key of .pre-commit-config.yaml, or this script changed,
#   - a changed path contains a newline anywhere, or a neighbour path needs quoting.
# Renames are split into delete+add (--no-renames) so the old path's consumers are
# found, a directory a rename left also selects the files naming it, and
# `# shellcheck source=` directive edges count as source edges.
#
# Usage: shellcheck-pr-range.sh [--dry-run] <base-sha>
#    or: shellcheck-pr-range.sh --sweep <list-file>
#   --dry-run prints "ALL <reason>" or "FILES" + the file list, runs nothing.
#   --sweep bins and lints exactly the newline-separated paths in <list-file>, with no selection
#   (scripts/ci/shellcheck-sweep-parity.sh compares it with one serial run).
set -u

dry=0
touched=0
nobins=0
cache_on=0
cache_ok=0
sweepfile=""
while :; do
  case "${1:-}" in
    --dry-run) dry=1; shift ;;
    --touched) touched=1; shift ;;
    *) break ;;
  esac
done
if [ "$touched" = 1 ] && [ -n "${GITHUB_ACTIONS:-}" ]; then echo "shellcheck-pr-range: --touched is a local-only scope, CI runs the full closure" >&2; exit 2; fi
if [ "${1:-}" = "--sweep" ]; then sweepfile="${2:?usage: shellcheck-pr-range.sh --sweep <list-file>}"; set -- sweep; fi
base="${1:?usage: shellcheck-pr-range.sh [--dry-run] <base-sha>}"
sem="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../lib/suite-semaphore.sh"
if [ "$dry" = 0 ]; then
  # shellcheck source=../lib/suite-semaphore.sh
  { [ -f "$sem" ] && . "$sem"; } || echo "shellcheck-pr-range: $sem is missing" >&2
  if ! declare -F suite_sem_heavy_acquire >/dev/null || ! suite_sem_heavy_acquire heavy-lint "bash scripts/ci/shellcheck-pr-range.sh ${sweepfile:+--sweep }$(printf %q "${sweepfile:-$base}")"; then
    echo "shellcheck-pr-range: NOT RUN, no heavy-lint slot (the line above says why)" >&2
    exit 75
  fi
  trap 'suite_sem_heavy_release' EXIT
fi

src_re='(^|[;&|{(![:space:]])(source|\.)[[:space:]]'
dir_re='shellcheck[[:space:]].*source='

sc_blk() { awk '/^[^[:space:]#]/ { top = ($0 !~ /^repos:/); on = 0 } /^  - repo:/ { on = /shellcheck-py/ } top || on { print }'; }

run_all() {
  echo "shellcheck-pr-range: ALL FILES ($1)" >&2
  if [ "$dry" = 1 ]; then echo "ALL $1"; exit 0; fi
  sweep_all
}

# file it sources, transitively, over the source/`.`/`# shellcheck source=` edges. A name is
subset=""
serial_sweep() {
  if [ -n "$subset" ]; then
    set -o pipefail
    printf '%s\n' "$subset" | tr '\n' '\0' | xargs -0 pre-commit run shellcheck --show-diff-on-failure --hook-stage manual --files
    exit $?
  fi
  exec pre-commit run shellcheck --all-files --show-diff-on-failure --hook-stage manual
}
shell_typed() {
  local py pc sb a b cands=""
  local prog='import os, sys
try:
    from identify import identify
except Exception:
    sys.exit(3)
out = sys.stdout.buffer
for raw in sys.stdin.buffer.read().split(b"\n"):
    if not raw:
        continue
    try:
        shell = "shell" in identify.tags_from_path(os.fsdecode(raw))
    except Exception:
        shell = True
    if shell:
        out.write(raw + b"\n")'
  if [ -n "${SHELLCHECK_RANGE_PY+x}" ]; then
    cands=$SHELLCHECK_RANGE_PY
  else
    if pc=$(command -v pre-commit) && sb=$(head -n 1 "$pc" 2> /dev/null); then
      sb=${sb#\#!}
      read -r a b <<< "$sb"
      case "${a##*/}" in env) a=$(command -v "$b") || a="" ;; esac # swallow-ok: no resolvable interpreter, the next candidate is tried
      cands=$a
    fi
    cands="$cands
python3"
  fi
  while IFS= read -r py; do
    [ -n "$py" ] || continue
    "$py" -I -c "$prog" < "$1" 2> /dev/null && return 0 # read-sink-ok: $1 is the sweep's own plan list in its mktemp dir, never a caller path
  done <<EOF
$cands
EOF
  return 1
}
stage_t() {
  echo "shellcheck-pr-range: stage $1 took $((SECONDS - t_stage))s" >&2
  t_stage=$SECONDS
}
sweep_plan() {
  local plan cap dflt=1
  n=$(nproc 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null) || n=1 # swallow-ok: no CPU count means no parallelism, the serial sweep runs
  [ "${n:-1}" -gt 1 ] 2>/dev/null || serial_sweep
  [ -z "${GITHUB_ACTIONS:-}" ] || dflt=2
  cap=${SHELLCHECK_RANGE_JOBS:-$dflt}
  case "$cap" in '' | *[!0-9]* | 0) cap=$dflt ;; esac
  jobs=$cap
  [ "$cap" -gt 1 ] || cap=2
  if [ "$n" -gt "$cap" ]; then n=$cap; fi
  # prim-ok: ci.yml runs a BASE-commit copy extracted to RUNNER_TEMP with no scripts/lib, so it cannot source prim.sh
  sd=$(mktemp -d "${TMPDIR:-/tmp}/shellcheck-pr-range.XXXXXX") || serial_sweep
  if [ -n "$subset" ]; then plan=$subset; else plan=$(git ls-files) || serial_sweep; fi
  case "$plan" in '"'* | *'
"'*) rm -rf "$sd"; serial_sweep ;; esac
  printf '%s\n' "$plan" > "$sd/files" || { rm -rf "$sd"; serial_sweep; }
  printf '%s\n' "$plan" | tr '\n' '\0' | xargs -0 wc -c -- > "$sd/sizes" 2>/dev/null || : # swallow-ok: a missing size only flattens the weights
  { shell_typed "$sd/files" > "$sd/shell" && [ -s "$sd/shell" ]; } || cp "$sd/files" "$sd/shell" || { rm -rf "$sd"; serial_sweep; }
  git grep -n -I -E -e "$src_re" -e "$dir_re" -- . > "$sd/grep" 2>/dev/null || [ "$?" -eq 1 ] || { rm -rf "$sd"; serial_sweep; }
  stage_t sweep_plan
}
cache_filter() {
  local cdir=${SHELLCHECK_RESULT_CACHE:-} cf cfgsha f selfsha usersha hookblk
  local -a shabin
  [ "$cache_ok" = 1 ] && [ -n "$cdir" ] || return 1
  [ -z "${SKIP:-}" ] || { echo "shellcheck-pr-range: result cache off (SKIP is set), full lint" >&2; return 1; }
  if command -v sha256sum > /dev/null 2>&1; then shabin=(sha256sum); elif command -v shasum > /dev/null 2>&1; then shabin=(shasum -a 256); else echo "shellcheck-pr-range: result cache off (no sha256 tool), full lint" >&2; return 1; fi
  [ -f .pre-commit-config.yaml ] || { echo "shellcheck-pr-range: result cache off (no .pre-commit-config.yaml), full lint" >&2; return 1; }
  hookblk=$(sc_blk < .pre-commit-config.yaml) || return 1
  case "$hookblk" in *"- repo: "*shellcheck-py*) ;; *) echo "shellcheck-pr-range: result cache off (no shellcheck-py hook block found), full lint" >&2; return 1 ;; esac
  selfsha=$(declare -f sweep_pack sweep_lint cache_filter cache_merge cache_save | git hash-object --stdin) || return 1
  awk -F '\t' '$1 >= 0 { for (j = 3; j < NF; j += 2) print $j }' "$sd/closure" | sort -u > "$sd/cmembers" || return 1
  [ -s "$sd/cmembers" ] || return 1
  git hash-object --no-filters --stdin-paths < "$sd/cmembers" > "$sd/cshas" 2> /dev/null || { echo "shellcheck-pr-range: result cache off (a source file is unreadable), full lint" >&2; return 1; }
  [ "$(wc -l < "$sd/cmembers")" -eq "$(wc -l < "$sd/cshas")" ] || return 1
  paste "$sd/cmembers" "$sd/cshas" > "$sd/cshamap" || return 1
  git ls-files | grep -E '(^|/)[.]?shellcheckrc$' > "$sd/crc"
  [ "$?" -le 1 ] || return 1
  {
    echo "shellcheck-result-cache v1"
    echo "script $selfsha"
    echo "opts ${SHELLCHECK_OPTS:-}"
    printf '%s\n' "$hookblk"
    for f in "${HOME:-/nonexistent}/.shellcheckrc" "${XDG_CONFIG_HOME:-${HOME:-/nonexistent}/.config}/shellcheckrc"; do
      if [ -f "$f" ]; then usersha=$(git hash-object --no-filters "$f") || return 1; echo "user $f $usersha"; fi
    done
    git hash-object --no-filters --stdin-paths < "$sd/crc" > "$sd/crcsha" || return 1
    paste "$sd/crc" "$sd/crcsha" || return 1
  } > "$sd/ccfg" 2> /dev/null || { echo "shellcheck-pr-range: result cache off (config unreadable), full lint" >&2; return 1; }
  cfgsha=$("${shabin[@]}" < "$sd/ccfg") || return 1
  cfgsha=${cfgsha%% *}
  awk -F '\t' -v dir="$sd" -v cfg="$cfgsha" '
    FILENAME == ARGV[1] { sha[$1] = $2; next }
    $1 < 0 { next }
    {
      n++; f = dir "/km." n
      print cfg > f; print $2 > f
      for (j = 3; j < NF; j += 2) printf "%s\t%s\n", $j, sha[$j] > f
      close(f); print n "\t" $2 > (dir "/kidx")
    }' "$sd/cshamap" "$sd/closure" || return 1
  [ -s "$sd/kidx" ] || return 1
  ( cd "$sd" && "${shabin[@]}" km.* ) > "$sd/kdig" || return 1
  awk '
    FILENAME == ARGV[1] { i = index($0, "\t"); root[substr($0, 1, i - 1)] = substr($0, i + 1); next }
    { n = $2; sub(/^km\./, "", n); print root[n] "\t" $1 }' "$sd/kidx" "$sd/kdig" > "$sd/ckeys" || return 1
  [ "$(wc -l < "$sd/ckeys")" -eq "$(wc -l < "$sd/kidx")" ] || return 1
  : > "$sd/cvalid"
  cf=$cdir/clean.keys
  if [ -e "$cf" ]; then
    if [ -f "$cf" ] && awk 'NR == 1 { if ($0 != "shellcheck-result-cache v1") bad = 1; next } length($0) != 64 || $0 ~ /[^0-9a-f]/ { bad = 1 } END { exit (bad || NR < 1) }' "$cf" 2> /dev/null; then
      sed 1d "$cf" > "$sd/cvalid" || : > "$sd/cvalid"
    else
      echo "shellcheck-pr-range: result cache $cf is unreadable or malformed, full lint" >&2
    fi
  fi
  cache_on=1
  awk -F '\t' 'FILENAME == ARGV[1] { ok[$0] = 1; next } ($2 in ok) { print $1 }' "$sd/cvalid" "$sd/ckeys" > "$sd/skipped" || { : > "$sd/skipped"; return 1; }
  [ -s "$sd/skipped" ] || return 1
  awk -F '\t' 'FILENAME == ARGV[1] { skip[$0] = 1; next } !($2 in skip)' "$sd/skipped" "$sd/closure" > "$sd/closure.todo" || { : > "$sd/skipped"; return 1; }
  echo "shellcheck-pr-range: result cache skipped $(wc -l < "$sd/skipped" | tr -d ' ') of $(wc -l < "$sd/ckeys" | tr -d ' ') shell roots" >&2
  return 0
}
cache_merge() {
  local cdir=$1 cf lk=0 i=0 ok=1
  cf=$cdir/clean.keys
  mkdir -p "$cdir" || return 1
  if command -v flock > /dev/null 2>&1; then
    exec 9> "$cdir/clean.keys.lock" || return 1
    flock -w 30 9 || { exec 9>&-; return 1; } # prim-ok: the range script is a BASE-commit copy in CI, with no scripts/lib to source
  else
    while ! mkdir "$cdir/clean.keys.lock.d" 2> /dev/null; do # prim-ok: flock is absent on macOS and this script cannot source prim.sh
      i=$((i + 1))
      [ "$i" -le 300 ] || return 1
      sleep 0.1
    done
    lk=1
  fi
  : > "$sd/cold"
  if [ -f "$cf" ] && awk 'NR == 1 { if ($0 != "shellcheck-result-cache v1") bad = 1; next } length($0) != 64 || $0 ~ /[^0-9a-f]/ { bad = 1 } END { exit bad }' "$cf" 2> /dev/null; then
    sed 1d "$cf" > "$sd/cold" || : > "$sd/cold"
  fi
  { cat "$sd/cold"; cat "$sd/cnew"; } | sort -u > "$sd/cunion" || ok=0
  if [ "$ok" = 1 ] && [ "$(wc -l < "$sd/cunion")" -gt 50000 ]; then sort -u "$sd/cnew" > "$sd/cunion" || ok=0; fi
  if [ "$ok" = 1 ] && { echo "shellcheck-result-cache v1"; cat "$sd/cunion"; } > "$cdir/clean.keys.$$" && mv -f "$cdir/clean.keys.$$" "$cf"; then :; else ok=0; rm -f "$cdir/clean.keys.$$"; fi
  if [ "$lk" = 1 ]; then rmdir "$cdir/clean.keys.lock.d"; else exec 9>&-; fi
  [ "$ok" = 1 ]
}
cache_save() {
  local cdir=${SHELLCHECK_RESULT_CACHE:-} i k r
  [ "$cache_on" = 1 ] || return 0
  {
    [ ! -f "$sd/skipped" ] || cat "$sd/skipped"
    for i in "$sd"/bin.[0-9]*; do
      case "$i" in *.out | *.rc) continue ;; esac
      [ -f "$i" ] || continue
      r=$(cat "$i.rc" 2> /dev/null) || continue
      [ "$r" = 0 ] || continue
      k=${i##*/bin.}
      cat "$sd/roots.$k"
    done
  } | sort -u > "$sd/cclean"
  awk -F '\t' 'FILENAME == ARGV[1] { ok[$0] = 1; next } ($1 in ok) { print $2 }' "$sd/cclean" "$sd/ckeys" | sort -u > "$sd/cnew"
  if cache_merge "$cdir"; then
    echo "shellcheck-pr-range: result cache holds $(wc -l < "$sd/cnew" | tr -d ' ') clean keys from this run" >&2
  else
    echo "shellcheck-pr-range: result cache not written" >&2
  fi
  return 0
}
sweep_pack() {
  local pk=$sd/closure
  awk '
    function edge(a, b) { if (a != b && !((a SUBSEP b) in ed)) { ed[a, b] = 1; adj[a] = adj[a] b "\n" } }
    function wgt(x) { return ((x in wt) ? wt[x] : 0) + 1 }
    FILENAME == ARGV[1] { n++; f[n] = $0; isf[$0] = 1; k = split($0, q, "/"); byname[q[k]] = byname[q[k]] "\n" $0; next }
    FILENAME == ARGV[2] { sh[$0] = 1; next }
    FILENAME == ARGV[3] { s = $0; sub(/^[ \t]+/, "", s); v = s + 0; sub(/^[0-9]+ /, "", s); wt[s] = v; next }
    {
      i = index($0, ":"); file = substr($0, 1, i - 1); rest = substr($0, i + 1); sub(/^[0-9]+:/, "", rest)
      if (!(file in isf) || !(file in sh)) next
      if (rest ~ /^[[:space:]]*#/ && rest !~ /shellcheck[[:space:]]+source=/) next
      d = file; sub(/[^\/]*$/, "", d)
      while (match(rest, /[A-Za-z0-9_.\/+-]*[A-Za-z0-9_+#-]\.(sh|bash)/)) {
        nm = substr(rest, RSTART, RLENGTH); pre = (RSTART > 1) ? substr(rest, RSTART - 1, 1) : ""
        rest = substr(rest, RSTART + RLENGTH)
        if (pre == "$") sub(/^[A-Za-z_][A-Za-z0-9_]*\//, "", nm)
        sub(/^(\.\.?\/)+/, "", nm); sub(/^\/+/, "", nm)
        k = split(nm, q, "/"); base = q[k]
        if (k == 1 && ((d base) in isf)) { edge(file, d base); continue }
        m = split(byname[base], c, "\n")
        for (j = 1; j <= m; j++) if (c[j] != "" && (k == 1 || c[j] == nm || substr(c[j], length(c[j]) - length(nm)) == "/" nm)) edge(file, c[j])
      }
    }
    END {
      for (i = 1; i <= n; i++) {
        r = f[i]
        if (!(r in sh)) { printf "-1\t%s\n", r; continue }
        sp = 0; cnt = 0; stack[++sp] = r; vis[r] = i
        while (sp > 0) {
          x = stack[sp--]; mem[++cnt] = x
          m = split(adj[x], t, "\n")
          for (j = 1; j <= m; j++) if (t[j] != "" && vis[t[j]] != i) { vis[t[j]] = i; stack[++sp] = t[j] }
        }
        tot = 0; line = ""
        for (j = 1; j <= cnt; j++) { tot += wgt(mem[j]); line = line "\t" mem[j] "\t" wgt(mem[j]) }
        printf "%d\t%s%s\n", tot, r, line
      }
    }' "$sd/files" "$sd/shell" "$sd/sizes" "$sd/grep" | sort -t "$(printf '\t')" -k1,1nr -k2,2 > "$sd/closure" || { rm -rf "$sd"; serial_sweep; }
  ! cache_filter || pk=$sd/closure.todo
  awk -F '\t' -v P="$n" -v sd="$sd" '
    $1 < 0 { b = nf++ % P + 1; nfill[b]++; fill[b, nfill[b]] = $2; nroot[b]++; roots[b, nroot[b]] = $2; used[b] = 1; next }
    {
      best = 0
      for (b = 1; b <= P; b++) {
        add = 0
        for (j = 3; j < NF; j += 2) if (!((b, $j) in inb)) add += $(j + 1)
        if (best == 0 || load[b] + add < bl) { best = b; bl = load[b] + add }
      }
      b = best; used[b] = 1; load[b] = bl
      for (j = 3; j < NF; j += 2) if (!((b, $j) in inb)) { inb[b, $j] = 1; nlib[b]++; lib[b, nlib[b]] = $j }
      isroot[b, $2] = 1; nroot[b]++; roots[b, nroot[b]] = $2
    }
    END {
      for (b = 1; b <= P; b++) {
        if (!used[b]) continue
        printf "" > (sd "/bin." b)
        for (j = 1; j <= nlib[b]; j++) if (!((b, lib[b, j]) in isroot)) print lib[b, j] >> (sd "/bin." b)
        for (j = 1; j <= nroot[b]; j++) {
          print roots[b, j] > (sd "/roots." b)
          if (!((b, roots[b, j]) in inb)) continue
          print roots[b, j] >> (sd "/bin." b)
        }
        for (j = 1; j <= nfill[b]; j++) print fill[b, j] >> (sd "/fill." b)
        close(sd "/bin." b); close(sd "/roots." b); close(sd "/fill." b)
      }
    }' "$pk" || { rm -rf "$sd"; serial_sweep; }
  stage_t sweep_pack
}
sweep_verify() {
  local i k nb
  set -- "$sd"/bin.*
  if [ -f "$1" ]; then
    nb=$#
  else
    [ "$cache_on" = 1 ] && [ -s "$sd/skipped" ] || { rm -rf "$sd"; serial_sweep; }
    nb=0
    nobins=1
  fi
  sort "$sd/files" > "$sd/files.s"
  { [ ! -f "$sd/skipped" ] || cat "$sd/skipped"; [ "$nobins" = 1 ] || cat "$sd"/roots.*; } | sort > "$sd/rootsall.s"
  cmp -s "$sd/files.s" "$sd/rootsall.s" || { rm -rf "$sd"; serial_sweep; }
  [ "$nobins" = 0 ] || { echo "shellcheck-pr-range: every shell root hit the result cache, nothing to lint" >&2; stage_t sweep_verify; return 0; }
  for i in "$sd"/bin.*; do
    k=${i##*/bin.}
    { cat "$i"; [ ! -f "$sd/fill.$k" ] || cat "$sd/fill.$k"; } | sort -u > "$sd/held.s"
    sort "$sd/roots.$k" > "$sd/root.s"
    [ -z "$(comm -13 "$sd/held.s" "$sd/root.s")" ] || { rm -rf "$sd"; serial_sweep; }
  done
  echo "shellcheck-pr-range: parallel full sweep over $nb bins ($(cat "$sd"/bin.* | wc -l | tr -d ' ') shell inputs for $(wc -l < "$sd/files" | tr -d ' ') files)" >&2
  if [ -n "${SHELLCHECK_RANGE_KEEP_PLAN:-}" ]; then
    mkdir -p "$SHELLCHECK_RANGE_KEEP_PLAN" || exit 1
    for i in "$sd"/bin.* "$sd"/fill.* "$sd"/roots.* "$sd/skipped"; do
      if [ -f "$i" ]; then cp "$i" "$SHELLCHECK_RANGE_KEEP_PLAN/" || exit 1; fi
    done
  fi
  for i in "$sd"/bin.*; do
    [ "$(wc -c < "$i")" -le 100000 ] || { rm -rf "$sd"; serial_sweep; }
  done
  stage_t sweep_verify
}
sweep_lint() {
  local i k r running=0
  [ "$nobins" = 0 ] || { stage_t sweep_lint; return 0; }
  for i in "$sd"/bin.*; do
    k=${i##*/bin.}
    ( set -o pipefail; tb=$SECONDS; { cat "$i"; [ ! -f "$sd/fill.$k" ] || cat "$sd/fill.$k"; } | tr '\n' '\0' | xargs -0 pre-commit run shellcheck --show-diff-on-failure --hook-stage manual --files > "$i.out" 2>&1; echo $? > "$i.rc"; echo "shellcheck-pr-range: bin $k took $((SECONDS - tb))s over $(wc -l < "$i" | tr -d " ") inputs" >&2 ) &
    running=$((running + 1))
    [ "$running" -lt "$jobs" ] || { wait; running=0; }
  done
  wait
  for i in "$sd"/bin.[0-9]*; do
    case "$i" in *.out | *.rc) continue ;; esac
    [ -f "$i.out" ] || [ "$rc" -ne 0 ] || rc=1
    r=$(cat "$i.rc" 2>/dev/null) || r=1 # swallow-ok: a missing rc is a failed bin
    case "$r" in '' | *[!0-9]*) r=1 ;; esac
    [ "$rc" -ne 0 ] || rc=$r
  done
  stage_t sweep_lint
}
sweep_dedup() {
  set -- "$sd"/bin.*.out
  [ -f "$1" ] || return 0
  awk '
    function flush() { if (blk != "") { sub(/\n+$/, "", blk); if (!(blk in seen)) { seen[blk] = 1; print blk; print "" } } blk = "" }
    FNR == 1 { flush(); mode = 0 }
    /^shellcheck\.\.\.+(Passed|Failed|Skipped)/ { flush(); mode = 0; print; next }
    /^In .* line [0-9]+:$/ { flush(); mode = 1; blk = $0; next }
    /^For more information:$/ { flush(); mode = 2; pend = 1; next }
    mode == 1 { blk = blk "\n" $0; next }
    mode == 2 { if ($0 ~ /^  https?:/) { if (!($0 in url)) { url[$0] = 1; if (pend) { print "For more information:"; pend = 0 } print } next } if ($0 == "") next; mode = 0 }
    { print }
    END { flush() }' "$@" || rc=1 # swallow-ok: a failed dedup is an unclean sweep, never a quiet pass
  stage_t sweep_dedup
}
sweep_all() {
  local rc=0 sd n jobs
  [ $# -eq 0 ] || subset=$1
  t_lint=$SECONDS
  t_stage=$SECONDS
  sweep_plan
  sweep_pack
  sweep_verify
  sweep_lint
  sweep_dedup
  cache_save
  rm -rf "$sd"
  echo "shellcheck-pr-range: lint took $((SECONDS - t_lint))s" >&2
  exit "$rc"
}

git() { command git -c core.quotePath=false "$@"; }
if [ -n "$sweepfile" ]; then
  sweeplist=$(grep -v '^$' "$sweepfile" 2> /dev/null) || sweeplist="" # swallow-ok: an unreadable or blank list is refused just below
  [ -n "$sweeplist" ] || { echo "shellcheck-pr-range: --sweep list $sweepfile is missing or empty" >&2; exit 2; }
  cache_ok=1
  sweep_all "$sweeplist"
fi
dz=$(mktemp "${TMPDIR:-/tmp}/shellcheck-pr-range.XXXXXX") || run_all "mktemp failed"
trap '[ "$dry" = 1 ] || suite_sem_heavy_release; rm -f "$dz" "$dz.b"' EXIT
t_sel=$SECONDS
rng="$base...HEAD"
if [ "${GITHUB_EVENT_NAME:-}" = pull_request ] && git rev-parse -q --verify 'HEAD^2' > /dev/null && ! git rev-parse -q --verify 'HEAD^3' > /dev/null; then
  rng='HEAD^1...HEAD^2'
fi
git diff -z --no-renames --name-only --diff-filter=ACMRTD "$rng" > "$dz" || run_all "git diff failed"
changed=$(tr '\0' '\n' < "$dz") || run_all "changed list read failed"
[ "$(tr -d '\0' < "$dz" | wc -c)" -eq "$(tr -d '\0\n' < "$dz" | wc -c)" ] || run_all "newline in a changed path"
[ -n "$changed" ] || { echo "shellcheck-pr-range: no changed files" >&2; [ "$dry" = 1 ] && echo "FILES"; exit 0; }

is_shell() {
  case "$1" in
    *.md | *.markdown | *.txt | *.rst | *.json | *.jsonc | *.yml | *.yaml | *.toml | *.xml | *.html | *.htm | *.css | *.svg | *.png | *.jpg | *.jpeg | *.gif | *.ico | *.pdf | *.lock | *.tsv | *.csv | *.js | *.mjs | *.cjs | *.jsx | *.ts | *.tsx | *.py | *.rb | *.sql | *.gql | *.graphql) ;;
    *) return 0 ;;
  esac
  local first='' src=$1 mb base_entry
  if [ ! -f "$1" ]; then
    mb=$(git merge-base "${rng%%...*}" "${rng##*...}") || run_all "merge base lookup failed"
    if git show "$mb:$1" > "$dz.b" 2> /dev/null; then
      src=$dz.b
    else
      base_entry=$(git --literal-pathspecs ls-tree --full-tree --name-only "$mb" -- "$1" 2> /dev/null) || run_all "base lookup of $1 failed"
      if [ -n "$base_entry" ] || { [ ! -e "$1" ] && [ ! -L "$1" ]; }; then
        run_all "base content of deleted $1 unreadable"
      fi
      return 1
    fi
  fi
  # read-sink-ok: $src is a path from the PR's own git diff or tracked tree (or its base copy), read for its first line only and never echoed
  IFS= read -r first 2> /dev/null < "$src"
  case "$first" in '#!'*sh* | '#!'*cbsd*) return 0 ;; esac
  return 1
}
if [ "$touched" = 1 ]; then
  files=""
  while IFS= read -r f; do
    [ -n "$f" ] && [ -f "$f" ] || continue
    case "$f" in '"'*) run_all "path needing quotes in the changed set" ;; esac
    is_shell "$f" || continue
    files="$files$f
"
  done <<EOF
$changed
EOF
  files=${files%?}
  [ -n "$files" ] || { echo "shellcheck-pr-range: no touched shell files" >&2; [ "$dry" = 1 ] && echo "FILES"; exit 0; }
  if [ "$dry" = 1 ]; then echo "FILES"; printf '%s\n' "$files"; exit 0; fi
  echo "shellcheck-pr-range: touched scope, $(printf '%s\n' "$files" | wc -l | tr -d ' ') changed shell files, no closure" >&2
  cache_ok=1
  sweep_all "$files"
fi

case "
$changed
" in
  *"
.shellcheckrc
"* | *"
shellcheckrc
"* | *"/.shellcheckrc
"* | *"/shellcheckrc
"* | *"
scripts/ci/shellcheck-pr-range.sh
"*) run_all "lint config or the range script changed" ;;
  *"
.pre-commit-config.yaml
"*)
    [ -f .pre-commit-config.yaml ] || run_all "head .pre-commit-config.yaml removed"
    git show "${rng%%...*}:.pre-commit-config.yaml" > "$dz.b" 2>/dev/null || run_all "base .pre-commit-config.yaml unreadable"
    case "$(sc_blk < "$dz.b")" in *"- repo: "*shellcheck-py*) ;; *) run_all "no shellcheck-py hook block at base" ;; esac
    [ "$(sc_blk < "$dz.b")" = "$(sc_blk < .pre-commit-config.yaml)" ] || run_all "shellcheck hook or top-level config changed in .pre-commit-config.yaml"
    rm -f "$dz.b"
    ;;
esac

git diff -z -M --name-status --diff-filter=R "$rng" > "$dz" || run_all "git diff -M failed"
olddirs=$(set -o pipefail; tr '\0' '\n' < "$dz" | awk 'NR % 3 == 2 { o = $0 } NR % 3 == 0 { od = o; nd = $0; sub(/[^\/]*$/, "", od); sub(/[^\/]*$/, "", nd); if (od != "" && od != nd) print od }' | sort -u) || run_all "renamed directory list failed"

tracked=$(git ls-files) || run_all "git ls-files failed"
list=$(mktemp "${TMPDIR:-/tmp}/shellcheck-pr-range.XXXXXX") ||run_all "mktemp failed"
trap '[ "$dry" = 1 ] || suite_sem_heavy_release; rm -f "$dz" "$dz.b" "$list" "$list.n" "$list.g" "$list.s" "$list.q"' EXIT
# every source/. line and `# shellcheck source=` directive in the tree, grepped ONCE: the
case "$tracked" in *:*) run_all "a tracked path contains a colon" ;; esac
git grep -n -I -E -e "$src_re" -e "$dir_re" -- . > "$list.g" 2>/dev/null || [ "$?" -eq 1 ] || run_all "git grep failed"

cmd_pos() {
  local l b
  local prog='s/^(([^"'"'"'\\]|\\.)*)("([^"\\$`]|\\.|\$[^("\\])*"|'"'"'[^'"'"']*'"'"')/\1_/'
  while IFS= read -r l; do
    b=$(printf '%s\n' "$l" | sed -E -e ':a' -e "$prog" -e 'ta')
    grep -qE -e "$src_re" < <(printf '%s\n' "$b") && printf '%s\n' "$l"
  done
  return 0
}
# consumers of $1: a source/. line or a `# shellcheck source=` directive naming it
consumers() { ( set -o pipefail; N="$1" awk '{ c = $0; sub(/^[^:]*:[0-9]+:/, "", c); if (index(c, ENVIRON["N"])) { sub(/:.*/, ""); print } }' "$list.g" | sort -u > "$list.n" ); }
cut -d: -f1 "$list.g" > "$list.s" || run_all "source file list failed"
sort -u "$list.s" > "$list.n" || run_all "source file sort failed"
: > "$list.s" || run_all "source file list failed"
while IFS= read -r p; do
  is_shell "$p" || continue
  printf '%s\n' "$p" >> "$list.s" || run_all "source file list failed"
done < "$list.n"
mv "$list.s" "$list.n" || run_all "source file list failed"
awk -F: 'FILENAME == ARGV[1] { sh[$0] = 1; next } ($1 in sh)' "$list.n" "$list.g" > "$list.s" || run_all "source line filter failed"
mv "$list.s" "$list.g" || run_all "source line filter failed"

printf '%s\n' "$changed" > "$list" || run_all "neighbour list write failed"
while IFS= read -r d; do
  [ -n "$d" ] || continue
  consumers "$d"
  rc=$?
  [ "$rc" -eq 0 ] || run_all "consumer lookup failed on $d"
  cat "$list.n" >> "$list" || run_all "neighbour list write failed"
done <<EOF
$olddirs
EOF
while IFS= read -r f; do
  [ -n "$f" ] || continue
  is_shell "$f" || continue
  b=$(basename "$f")
  consumers "$b"
  rc=$?
  [ "$rc" -eq 0 ] || run_all "consumer lookup failed on $f"
  cat "$list.n" >> "$list" || run_all "neighbour list write failed"
  [ -f "$f" ] || continue
  # a source line under a `# shellcheck source=<x>.sh` directive is static: the directive names its
  # `# shellcheck disable=`, do not break the cover, a blank or code line does
  mark=$(printf '\001')
  lines=$(sed -E -e "/^[[:space:]]*#[[:space:]]*shellcheck[[:space:]].*source=[^[:space:]]+\.(sh|bash)([[:space:]]|\$)/{" -e ':a' -e 'n' -e '/^[[:space:]]*#/ba' -e "s/^/$mark/" -e '}' "$f" 2>/dev/null | grep -E -e "$src_re" | grep -v "^$mark" | grep -v '^[[:space:]]*#' | sed 's/[[:space:]]#.*$//' | cmd_pos)
  [ -n "$lines" ] || continue
  nolit=$(printf '%s\n' "$lines" | grep -vE '[A-Za-z0-9_.+-]+\.(sh|bash)')
  lines=$(printf '%s\n' "$lines" | grep -E '[A-Za-z0-9_.+-]+\.(sh|bash)')
  if [ -n "$nolit" ]; then
    if [ -z "${shnames+x}" ]; then
      sb=$(git grep -l -I -E -e '^#!.*(sh|cbsd)' -- .) || [ "$?" -eq 1 ] || run_all "git grep failed on shebangs"
      shnames=$({ printf '%s\n' "$sb" | awk -F/ 'NF && $NF !~ /\.(sh|bash)$/ { print $NF }'; printf '%s\n' "$tracked" | awk -F/ 'NF && ($NF ~ /^\.?[^.]*$/ || $NF ~ /\.(bats|ksh|zsh|dash|ash|csh|tcsh)$/) { print $NF }'; } | sort -u)
    fi
    ops=$(printf '%s\n' "$nolit" | grep -oE '(^|[;&|{(![:space:]])(source|\.)[[:space:]]+[^[:space:];&|)]*')
    grep -qE '\$\(|`' <<< "$ops" && run_all "command substitution in a source operand in $f"
    tails=$(sed -E -e 's/^.*(source|\.)[[:space:]]+//' -e "s/[\"']//g" -e 's/.*\///' -e 's/^(\$\{[^}]*\}|\$[A-Za-z_][A-Za-z0-9_]*)//' <<< "$ops")
    if [ -n "$shnames" ] && grep -qxF -e "$shnames" <<< "$tails"; then
      run_all "source line naming a shell file without a .sh/.bash name in $f"
    fi
  fi
  [ -n "$lines" ] || continue
  grep -qE '(\$\{[^}]*\}|\$[A-Za-z_][A-Za-z0-9_]*)[A-Za-z0-9_.+-]*\.(sh|bash)' < <(printf '%s\n' "$lines") && run_all "variable-glued source name in $f"
done <<EOF
$changed
EOF
done_set=""
i=0
while :; do
  i=$((i + 1))
  [ "$i" -le 20 ] || run_all "neighbour closure did not converge"
  cur=$(sort -u "$list") || run_all "neighbour sort failed"
  todo=$(printf '%s\n' "$cur" | grep -vxF -e "$done_set" -e '')
  [ "$?" -le 1 ] || run_all "neighbour filter failed"
  [ -n "$todo" ] || break
  done_set=$cur
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    is_shell "$f" || continue
    consumers "$(basename "$f")"
    rc=$?
    [ "$rc" -eq 0 ] || run_all "consumer lookup failed on $f"
    cat "$list.n" >> "$list" || run_all "neighbour list write failed"
  done <<EOF
$todo
EOF
done
printf '%s\n' "$tracked" > "$list.n" || run_all "tracked list write failed"
sort -u "$list" > "$list.q" || run_all "forward closure sort failed"
awk '
  function add(a, b) { dep[a] = dep[a] "\n" b }
  function norm(p, s, o, k, i, n2, out) {
    k = split(p, s, "/")
    for (i = 1; i <= k; i++) {
      if (s[i] == "..") { if (n2) n2--; continue }
      if (s[i] != "" && s[i] != ".") o[++n2] = s[i]
    }
    for (i = 1; i <= n2; i++) out = out (i > 1 ? "/" : "") o[i]
    return out
  }
  function ref(w, nm, pre, k, q, base, m, t, j, lit, link, seg, part, sib, hit) {
    while (match(w, /[A-Za-z0-9_.\/+#\001-]*[A-Za-z0-9_+#\001-]\.(sh|bash)/)) {
      nm = substr(w, RSTART, RLENGTH); pre = (RSTART > 1) ? substr(w, RSTART - 1, 1) : ""
      w = substr(w, RSTART + RLENGTH)
      if (pre == "$") sub(/^[A-Za-z_][A-Za-z0-9_]*\//, "", nm)
      gsub(/\001/, " ", nm)
      lit = (pre != "$" && pre != "}")
      seg = split(nm, q, "/"); part = ""; link = 0
      for (j = 1; j < seg; j++) {
        part = part q[j]
        if ((norm(part) in isf) || (norm(d part) in isf)) link = 1
        part = part "/"
      }
      sib = norm(d nm); nm = norm(nm)
      k = split(nm, q, "/"); base = q[k]; hit = 0
      if (lit && (sib in isf)) { add(f, sib); hit = 1 }
      if (k == 1 && lit && (base in isf)) { add(f, base); hit = 1 }
      if (k == 1 && hit && !link) continue
      m = split(byname[base], t, "\n")
      for (j = 2; j <= m; j++) if (k == 1 || t[j] == nm || substr(t[j], length(t[j]) - length(nm)) == "/" nm) { add(f, t[j]); hit = 1 }
      if (!hit || link) for (j = 2; j <= m; j++) add(f, t[j])
    }
  }
  function uncomment(c, i, n, ch, q, prev) {
    q = ""; prev = " "; n = length(c)
    for (i = 1; i <= n; i++) {
      ch = substr(c, i, 1)
      if (q == "") {
        if (ch == "\\") { i++; prev = "x"; continue }
        if (ch == "\"" || ch == "\047") q = ch
        else if (ch == "#" && prev ~ /[[:space:]]/) return substr(c, 1, i - 1)
      } else if (ch == q) q = ""
      else if (q == "\"" && ch == "\\") i++
      prev = ch
    }
    return c
  }
  function unword(w, i, n, ch, q, out) {
    q = ""; n = length(w)
    for (i = 1; i <= n; i++) {
      ch = substr(w, i, 1)
      if (q == "" && ch == "\\") { i++; ch = substr(w, i, 1) }
      else if (q == "" && (ch == "\"" || ch == "\047")) { q = ch; continue }
      else if (q != "" && ch == q) { q = ""; continue }
      else if (q == "\"" && ch == "\\" && substr(w, i + 1, 1) ~ /[$"\\`]/) { i++; ch = substr(w, i, 1) }
      out = out (ch ~ /[[:space:]]/ ? "\001" : ch)
    }
    return out
  }
  function operands(c, w, n) {
    while (match(c, /(^|[;&|{(![:space:]])(source|\.)[[:space:]]+/)) {
      c = substr(c, RSTART + RLENGTH)
      for (n = 0; n < 2; n++) {
        if (!match(c, /^(\\.|[^[:space:];&|<>"\047\\]|"(\\.|[^"\\])*"|\047[^\047]*\047)+/)) break
        w = unword(substr(c, 1, RLENGTH))
        if (n == 0 && w == "--") {
          c = substr(c, RLENGTH + 1)
          if (!match(c, /^[[:space:]]+/)) break
          c = substr(c, RLENGTH + 1)
          continue
        }
        ref(w); break
      }
    }
  }
  FILENAME == ARGV[1] { isf[$0] = 1; k = split($0, q, "/"); byname[q[k]] = byname[q[k]] "\n" $0; next }
  FILENAME == ARGV[2] {
    i = index($0, ":"); f = substr($0, 1, i - 1); c = substr($0, i + 1); sub(/^[0-9]+:/, "", c)
    directive = (c ~ /^[[:space:]]*#/)
    if (directive) {
      if (!sub(/^[[:space:]]*#[[:space:]]*shellcheck[[:space:]].*source=/, "", c)) next
      sub(/[[:space:]].*$/, "", c)
      if (c !~ /\.(sh|bash)$/) { sub(/.*\//, "", c); m = split(byname[c], t, "\n"); for (j = 2; j <= m; j++) add(f, t[j]); next }
    }
    d = f; sub(/[^\/]*$/, "", d)
    if (directive) { ref(c); next }
    c = uncomment(c)
    operands(c)
    if (sub(/\$\([^()]*\)/, "$X", c)) {
      while (sub(/\$\([^()]*\)/, "$X", c)) { }
      operands(c)
    }
    next
  }
  { queue[++n] = $0; seen[$0] = 1 }
  END {
    for (h = 1; h <= n; h++) {
      m = split(dep[queue[h]], t, "\n")
      for (j = 2; j <= m; j++) if (!(t[j] in seen)) { seen[t[j]] = 1; queue[++n] = t[j]; print t[j] }
    }
  }' "$list.n" "$list.g" "$list.q" > "$list.s" || run_all "forward closure failed"
cat "$list.s" >> "$list" || run_all "forward closure failed"
rm -f "$list.n" "$list.s" "$list.q"

grep -q '^"' "$list" && run_all "path needing quotes in the neighbour set"
sort -u "$list" > "$list.q" || run_all "neighbour sort failed"
files=$(while IFS= read -r p; do if [ -f "$p" ]; then printf '%s\n' "$p"; fi; done < "$list.q") || run_all "neighbour list failed"
[ -n "$files" ] || { echo "shellcheck-pr-range: nothing lintable (only deletions)" >&2; [ "$dry" = 1 ] && echo "FILES"; exit 0; }

if [ "$dry" = 1 ]; then echo "shellcheck-pr-range: selection took $((SECONDS - t_sel))s" >&2; echo "FILES"; printf '%s\n' "$files"; exit 0; fi
echo "shellcheck-pr-range: $(printf '%s\n' "$files" | wc -l) files (changed + neighbours), selection took $((SECONDS - t_sel))s" >&2
cache_ok=1
sweep_all "$files"
