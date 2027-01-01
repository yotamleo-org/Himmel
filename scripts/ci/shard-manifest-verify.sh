#!/usr/bin/env bash
# --absent-ok "<k> ...": shards the plan job left out because they had no suite
# Platform guard: bash 3.2+ and POSIX awk; the aggregator runs on Linux.
# Proves the shell-unit shards ran exactly what the selection picked, at this head.
set -uo pipefail
case "${1:-}" in
-h|--help)
  cat <<'EOF'
shard-manifest-verify.sh: prove the shards ran exactly what the selection picked, at this head.
Usage: shard-manifest-verify.sh --dir <d> --shards <n> --selection <file> --discovered <list>
                                [--absent-ok "<k> ..."]
--selection   impacted-selection.sh output, computed by the aggregator itself
--discovered  `run-shell-tests.sh --list .` at the same head, without the impacted filter
--absent-ok   shards left out on purpose, whose missing manifests are excused
Variables: SUITE_TIER_MODE, SUITE_TIERS_TSV (default: suite-tiers.tsv beside the script).
Exit: 0 OK, 1 the manifests do not match, 2 usage or unreadable input.
EOF
  exit 2 ;;
esac

dir="" shards="" selection="" discovered="" absent_ok=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --dir) dir="${2:-}"; shift 2 || break ;;
    --shards) shards="${2:-}"; shift 2 || break ;;
    --selection) selection="${2:-}"; shift 2 || break ;;
    --discovered) discovered="${2:-}"; shift 2 || break ;;
    --absent-ok) absent_ok="${2:-}"; shift 2 || break ;;
    *) echo "shard-manifest-verify: unknown argument '$1'" >&2; exit 2 ;;
  esac
done
if [ -z "$dir" ] || [ -z "$selection" ] || [ -z "$discovered" ] || ! [[ "$shards" =~ ^[1-9][0-9]*$ ]]; then
  echo "usage: shard-manifest-verify.sh --dir <d> --shards <n> --selection <file> --discovered <list> [--absent-ok \"<k> ...\"]" >&2
  exit 2
fi
for _a in $absent_ok; do
  case "$_a" in ''|*[!0-9]*) echo "shard-manifest-verify: --absent-ok wants shard numbers, got '$_a'" >&2; exit 2 ;; esac
done
if [ ! -r "$selection" ] || ! grep -qE '^mode (full|impacted)$' "$selection"; then
  echo "shard-manifest-verify: selection '$selection' is unreadable or has no mode line" >&2
  exit 2
fi
tiers_tsv="${SUITE_TIERS_TSV:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/suite-tiers.tsv}"
quar_lines=""
[ -r "$tiers_tsv" ] && quar_lines=$(awk -F'\t' '!/^#/ && $2 == "quarantine" { print "quar " $1 }' "$tiers_tsv")
pr_lines=""
[ -r "$tiers_tsv" ] && pr_lines=$(awk -F'\t' 'BEGIN { print "treadable" } !/^#/ && $1 != "" { print "rowed " $1 } !/^#/ && $2 == "pr" { print "ptier " $1 }' "$tiers_tsv")
disc_lines=""
[ -r "$discovered" ] && disc_lines=$(sed -n -e 's/^\[RUN \] \([^ ]*\).*/drun \1/p' -e 's/^\[SKIP\] \([^ ]*\) — tier: local .*/dlocal \1/p' -e 's/^\[SKIP\] \([^ ]*\) — capability: .*/dcap \1/p' -e 's/^\[SKIP\] \([^ ]*\).*/dskip \1/p' "$discovered")
if [ -z "$disc_lines" ]; then
  echo "shard-manifest-verify: discovered list '$discovered' is unreadable or names no suite" >&2
  exit 2
fi

ws_bad=$(sed -n -e 's/^suite //p' "$selection" | grep -E '[[:space:]]' | sed 's/^/selection: /' || true)
while IFS= read -r l; do
  case "$l" in
    '[RUN ] '*)
      p=${l#'[RUN ] '}
      case "$p" in *[[:space:]]*) ws_bad="${ws_bad}${ws_bad:+$'\n'}discovered: $p" ;; esac ;;
    '[SKIP] '*)
      p=${l#'[SKIP] '}
      first=${p%% *}
      rest=${p#"$first"}
      case "$first" in
        *[[:space:]]*) ws_bad="${ws_bad}${ws_bad:+$'\n'}discovered: $p" ;;
        *) case "$rest" in
             ''|' — '*) ;;
             *) ws_bad="${ws_bad}${ws_bad:+$'\n'}discovered: $p" ;;
           esac ;;
      esac ;;
  esac
done < "$discovered"
if [ -n "$ws_bad" ]; then
  while IFS= read -r l; do echo "FAIL: suite path contains whitespace ($l)"; done <<< "$ws_bad"
  echo "shard-manifest-verify: REFUSED — a suite path with whitespace cannot be accounted"
  exit 1
fi

HDR_RE='^(mode|reason|base|head|selector|changed|suite) '
want_hdr=$(grep -E "$HDR_RE" "$selection")
want_head=$(grep -m1 '^head ' "$selection")
mode=$(grep -m1 '^mode ' "$selection"); mode="${mode#mode }"

bad=0
bodies=""
k=1
while [ "$k" -le "$shards" ]; do
  m="$dir/manifest-shard$k.txt"
  if [ ! -r "$m" ]; then
    case " $absent_ok " in *" $k "*) k=$((k + 1)); continue ;; esac
    echo "FAIL: missing manifest for shard$k: $m"
    bad=1; k=$((k + 1)); continue
  fi
  got_head=$(grep -m1 '^head ' "$m")
  got_shard=$(grep -m1 '^shard ' "$m")
  if [ "$got_head" != "$want_head" ]; then
    echo "FAIL: shard$k: manifest '${got_head:-no head line}' != selection '$want_head'"
    bad=1
  elif [ "$(grep -E "$HDR_RE" "$m")" != "$want_hdr" ]; then
    echo "FAIL: shard$k: manifest header differs from the selection this job computed"
    diff <(printf '%s\n' "$want_hdr") <(grep -E "$HDR_RE" "$m") | sed 's/^/    /'
    bad=1
  fi
  if [ "$got_shard" != "shard $k/$shards" ]; then
    echo "FAIL: shard$k: want 'shard $k/$shards', found '${got_shard:-no shard line}'"
    bad=1
  fi
  ws_m=$(sed -n -E -e 's/^ran [^ ]* //p' -e 's/^(none|skip|unrun|notfound) //p' "$m" | grep -E '[[:space:]]' || true)
  if [ -n "$ws_m" ]; then
    while IFS= read -r l; do echo "FAIL: shard$k: suite path contains whitespace ($l)"; done <<< "$ws_m"
    bad=1
  fi
  bodies="${bodies}$(grep -E '^(ran|none|skip|unrun|notfound) ' "$m" | sed "s/^/$k /")"$'\n'
  k=$((k + 1))
done

acct=$( { grep '^suite ' "$selection" | sed 's/^suite /sel /'
          [ -z "$pr_lines" ] || printf '%s\n' "$pr_lines"
          printf '%s\n' "$disc_lines"
          [ -z "$quar_lines" ] || printf '%s\n' "$quar_lines"
          printf '%s' "$bodies"; } | awk -v mode="$mode" -v tier="${SUITE_TIER_MODE:-}" '
  function unselected_quarantine_skipped(p) { return mode == "impacted" && tier == "pr" && (p in quar) && !(p in sel) && (p in skipped) }
  $1 == "sel"   { sel[$2] = 1; order[++nsel] = $2; next }
  $1 == "ptier" { ptier[$2] = 1; next }
  $1 == "treadable" { treadable = 1; next }
  $1 == "rowed" { rowed[$2] = 1; next }
  $1 == "drun"  { drun[$2] = 1; dorder[++ndisc] = $2; next }
  $1 == "dcap" && tier == "pr" && (($2 in ptier) || (treadable && !($2 in rowed))) { drun[$2] = 1; dorder[++ndisc] = $2; next }
  $1 == "dcap"  { dskip[$2] = 1; next }
  $1 == "dlocal" && tier == "pr" && mode == "full" { drun[$2] = 1; dorder[++ndisc] = $2; next }
  $1 == "dlocal" { if (tier == "pr") dlocal[$2] = 1; else dskip[$2] = 1; next }
  $1 == "dskip" { dskip[$2] = 1; next }
  $1 == "quar"  { quar[$2] = 1; next }
  NF < 3 { next }
  $2 == "ran"      { runs[$4]++; if ($3 == "0") nran++; else if ($4 in quar) printf "NOTE: %s ran on shard%s with rc %s, quarantined in suite-tiers.tsv (uncovered)\n", $4, $1, $3; else printf "FAIL: %s ran on shard%s with rc %s\n", $4, $1, $3; next }
  $2 == "none"     { runs[$3]++; printf "NOTE: %s started on shard%s but ran no case (uncovered)\n", $3, $1; next }
  $2 == "unrun"    { printf "FAIL: %s was assigned to shard%s but left unrun\n", $3, $1; next }
  $2 == "skip"     { skipped[$3] = 1; next }
  $2 == "notfound" { missing[$3] = 1; next }
  END {
    for (p in runs) {
      if (runs[p] > 1) printf "FAIL: %s ran %d times across shards\n", p, runs[p]
      if (mode == "impacted" && !(p in sel) && !(tier == "pr" && (p in drun))) printf "FAIL: %s ran but was not selected\n", p
    }
    if (mode != "impacted" || tier == "pr") {
      for (i = 1; i <= ndisc; i++)
        if (!(dorder[i] in runs) && !unselected_quarantine_skipped(dorder[i])) printf "FAIL: %s never ran on any shard, though discovery lists it to run here\n", dorder[i]
    }
    if (mode == "impacted") for (i = 1; i <= nsel; i++) {
      p = order[i]
      if (p in runs) continue
      if (p in drun) { if (tier != "pr") printf "FAIL: selected %s never ran on any shard, though discovery lists it to run here\n", p }
      else if ((p in missing) && ((p in dskip) || (p in dlocal))) printf "FAIL: selected %s was recorded notfound, but discovery finds it here\n", p
      else if (p in missing)               printf "NOTE: selected %s was not discovered by the runner or the discovered list\n", p
      else if ((p in skipped) && (p in dskip)) printf "NOTE: selected %s was skipped by a standing filter (discovery skips it too)\n", p
      else if (p in dlocal)                printf "FAIL: selected %s never ran; its local tier does not exempt an impacted suite\n", p
      else if (p in skipped)               printf "FAIL: selected %s was skipped by a shard, but discovery does not list it\n", p
      else                                 printf "FAIL: selected %s never ran on any shard\n", p
    }
    print "ACCOUNTED"
  }')
acct_rc=$?
if [ "$acct_rc" -ne 0 ] || [ "$(tail -n 1 <<< "$acct")" != ACCOUNTED ]; then
  echo "FAIL: suite accounting failed (rc $acct_rc) — coverage was not checked"
  echo "shard-manifest-verify: REFUSED — the shards did not run the selection ($mode mode)"
  exit 1
fi
acct=$(grep -v '^ACCOUNTED$' <<< "$acct")
[ -z "$acct" ] || printf '%s\n' "$acct"
grep -q '^FAIL' <<< "$acct" && bad=1

if [ "$bad" -ne 0 ]; then
  echo "shard-manifest-verify: REFUSED — the shards did not run the selection ($mode mode)"
  exit 1
fi
n_sel=$(grep -c '^suite ' "$selection")
echo "OK: $shards shard manifest(s) match the $mode selection at ${want_head#head } ($n_sel selected)"
exit 0
