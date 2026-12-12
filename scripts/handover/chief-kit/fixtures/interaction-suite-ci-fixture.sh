#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2016,SC2031,SC2034,SC2154,SC2329  # names come from interaction-suite-fixture.sh
# scripts/handover/chief-kit/fixtures/interaction-suite-ci-fixture.sh - the CI-tested-base
# gh stub and fixtures shared by the two current-base-interaction suites. Sourced, never run,
# and only at the point of use: it rewrites the gh stub in $TOP/ghbin.
. "$SRC/scripts/lib/go-gate.sh"
iso() { date -u -d "@$1" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -r "$1" +%Y-%m-%dT%H:%M:%SZ; }
GHBIN="$TOP/ghbin"; mkdir -p "$GHBIN"
{
  printf '%s\n' '#!/usr/bin/env bash'
  cat <<'GHSTUB2'
printf '%s\n' "$*" >> "$GHD/calls"
[ ! -f "$GHD/sleep" ] || sleep 30
[ ! -f "$GHD/delay" ] || sleep "$(cat "$GHD/delay")"
key=$(printf '%s' "$2" | tr -c 'A-Za-z0-9' '_')
[ -f "$GHD/$key" ] || exit 1
cat "$GHD/$key"
GHSTUB2
} > "$GHBIN/gh"
chmod +x "$GHBIN/gh"
cx() { HIMMEL_TEST=1 INTERACTION_NWO=o/n INTERACTION_GH="$GHBIN/gh" GHD="$GHD" hx "$@"; }
gput() { cat > "$GHD/$(printf '%s' "$1" | tr -c 'A-Za-z0-9' '_')"; }
gfile() { printf '%s/%s' "$GHD" "$(printf '%s' "$1" | tr -c 'A-Za-z0-9' '_')"; }
gmut() { local f x; f=$(gfile "$1"); x=$(jq -c "${@:2}" "$f") && printf '%s' "$x" > "$f"; }
gdel() { rm -f "$GHD/$(printf '%s' "$1" | tr -c 'A-Za-z0-9' '_')"; }
runs_path() { printf 'repos/o/n/actions/runs?head_sha=%s&event=pull_request&per_page=100&page=%s' "$H" "${1:-1}"; }
jrun() {
  local c='"success"'; [ "${3:-}" = null ] && c=null || { [ -z "${3:-}" ] || c="\"$3\""; }
  printf '{"id":%s,"run_attempt":1,"path":"%s","head_sha":"%s","event":"pull_request","status":"%s","conclusion":%s,"created_at":"%s","updated_at":"%s","repository":{"full_name":"o/n"}}' \
    "$1" "${6:-.github/workflows/ci.yml}" "$H" "${2:-completed}" "$c" "${5:-$CREATED}" "${4:-2026-12-07T10:00:00Z}"
}
jruns() { local t="$1" out="" sep=""; shift; for r in "$@"; do out="$out$sep$r"; sep=","; done; printf '{"total_count":%s,"workflow_runs":[%s]}' "$t" "$out"; }
mklog() {
  local t=2026-12-07T13:41 m="$1" h="$2" b="$3" n="${4:-1}"
  printf '\xef\xbb\xbf%s:27.0389646Z Current runner version: %s\n' "$t" "'2.338.2'"
  printf '%s:27.6783438Z ##[group]Run actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1\n%s:27.6784701Z with:\n%s:27.6785293Z   fetch-depth: 0\n' "$t" "$t" "$t"
  printf '%s:38.5019675Z  * [new tag]             v1.1.1        -> v1.1.1\n' "$t"
  printf '%s:38.5020613Z  * [new ref]             %s -> pull/%s/merge\n%s:38.5022023Z ##[endgroup]\n' "$t" "$m" "$n" "$t"
  printf '%s:39.2897556Z HEAD is now at %s Merge %s into %s\n%s:39.2954636Z ##[endgroup]\n' "$t" "${m:0:9}" "$h" "$b" "$t"
  printf '%s:39.4644742Z ##[group]Run set -o pipefail\n%s:40.0000000Z \033[36;1mgit fetch\033[0m\n%s:54.7798921Z Post job cleanup.\n' "$t" "$t" "$t"
}
okjobs() { printf '{"total_count":2,"jobs":[{"id":9001,"name":"plan","status":"completed","conclusion":"success"},{"id":9002,"name":"lint","status":"completed","conclusion":"success"}]}'; }
gput_run() {
  local rid="$1" pj="$2" bci="$3" m t
  m=$(G merge-tree --write-tree --no-messages "$bci" "$H" | head -n 1)
  t="$m"; m=$(G commit-tree "$t" -p "$bci" -p "$H" -m ci)
  okjobs | sed "s/9001/$pj/" | gput "repos/o/n/actions/runs/$rid/attempts/1/jobs?per_page=100"
  mklog "$m" "$H" "$bci" > "$TOP/log.$rid"; gput "repos/o/n/actions/jobs/$pj/logs" < "$TOP/log.$rid"
  printf '{"sha":"%s","tree":{"sha":"%s"},"parents":[{"sha":"%s"},{"sha":"%s"}]}' "$m" "$t" "$bci" "$H" | gput "repos/o/n/git/commits/$m"
  CIM="$m" CIT="$t"
}
pr_h() { inv_h; }
b_later() { fx_append scripts/y/b.sh '# later'; }
ci_fx() {
  fx_new; fx_seal; A0=$MAIN0
  fx_co pr1; "${1:-pr_h}"; fx_pr 1
  fx_main; "${2:-inv_m}"; fx_push_main "ci base"; BCI=$B
  "${3:-b_later}"; fx_push_main "later main"
  GHD="$TOP/gh.$RANDOM"; mkdir -p "$GHD"
  rm -rf "$HANDOVER_DIR/.locks/interaction"
  CREATED=$(iso $(( $(date +%s) + 3600 )))
  jruns 1 "$(jrun 5001)" | gput "$(runs_path 1)"
  gput_run 5001 9001 "$BCI"; M1="$CIM"; T1="$CIT"
}
ckb() {
  cx classify 1 "$H"
  check "$1 ci_base" "$(kv ci_base)" "$2"
  case "$2" in unresolved:*) check "$1 falls back to A" "$(kv b0)" "$A0"; check "$1 source" "$(kv b0_source)" "merge-base:${2#unresolved:}" ;; esac
}
b_helperlib() { fx_append scripts/lib/helper-lib.sh 'W=1'; }
