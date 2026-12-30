#!/usr/bin/env bash
# Sources himmel-update.sh via its HIMMEL_UPDATE_LIB seam, so review-panel
# detection and the stale-cadence report run in isolation.
# Promise: an update does not rebuild under a running review, and it tells the user when a scheduled job's runner is out of date.
set -uo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
HIMMEL_UPDATE_LIB=1 . "$HERE/himmel-update.sh"
# shellcheck source=lib/himmel-tmp.sh
. "$HERE/lib/himmel-tmp.sh" || exit 1
tmp="$(himmel_tmp_mkdir himmel-update-lib)" || exit 1; trap 'rm -rf "$tmp"' EXIT
fail=0

check() {
  if grepq "$3" -E "$2"; then
    echo "ok: $1"
  else
    echo "FAIL: $1"; echo "  expected /$2/ in:"; printf '%s\n' "$3" | sed 's/^/    /'
    fail=1
  fi
}

export HOME="$tmp/suite-home"; mkdir -p "$HOME"
export CLAUDE_CONFIG_DIR="$tmp/suite-claude-config"; mkdir -p "$CLAUDE_CONFIG_DIR"
export HIMMEL_UPDATE_PROC_ROOT="$tmp/proc"; mkdir -p "$HIMMEL_UPDATE_PROC_ROOT"

unset PS_STUB_FAIL
# shellcheck disable=SC2329
ps() {
  [ "$*" = "-ww -eo pid=,args=" ] || return 2
  [ -z "${PS_STUB_FAIL:-}" ] || return 1
  printf '%s\n' "${PS_ROWS:-}"
}

mk_proc_argv() {
  local pid="$1"; shift
  mkdir -p "$HIMMEL_UPDATE_PROC_ROOT/$pid"
  printf '%s\0' "$@" > "$HIMMEL_UPDATE_PROC_ROOT/$pid/cmdline"
}

found() {
  local name="$1" want="$2" row="$3" got
  if got=$(PS_ROWS="$row" review_panels_in_flight) && [ "$got" = "$want" ]; then
    echo "ok: $name"
  else
    echo "FAIL: $name (got '$got', expected '$want')"; fail=1
  fi
}

found "critic-panel.sh is seen" "pid 4242 critic-panel.sh --head 0123abc --branch feat/x" \
  " 4242 bash /w/x/scripts/cr/critic-panel.sh --head 0123abc --branch feat/x --base main"
found "panel-first-pass.sh is seen" "pid 4300 panel-first-pass.sh --branch feat/y" \
  " 4300 /usr/bin/bash scripts/cr/panel-first-pass.sh --branch feat/y"
found "critic-first-pass.sh is seen" "pid 4301 critic-first-pass.sh" \
  " 4301 bash /w/y/scripts/cr/critic-first-pass.sh --model m"
found "script path with a space" "pid 4302 critic-panel.sh --branch feat/sp" \
  " 4302 bash /srv/J Smith/himmel/scripts/cr/critic-panel.sh --branch feat/sp"
found "shell options that take an argument" "pid 4303 critic-panel.sh --branch feat/o" \
  " 4303 bash -O extglob -o pipefail scripts/cr/critic-panel.sh --branch feat/o"
mk_proc_argv 4305 bash "./My Work/scripts/cr/critic-panel.sh" --branch feat/rel
found "relative script path with a space, exact argv" "pid 4305 critic-panel.sh --branch feat/rel" \
  " 4305 bash ./My Work/scripts/cr/critic-panel.sh --branch feat/rel"
found "relative script path with a space, argv unreadable" "pid 4306 critic-panel.sh --branch feat/nop" \
  " 4306 bash ./My Work/scripts/cr/critic-panel.sh --branch feat/nop"
mk_proc_argv 4307 bash --rcfile /dev/null /w/scripts/cr/critic-panel.sh --branch feat/rc
found "--rcfile takes its filename" "pid 4307 critic-panel.sh --branch feat/rc" \
  " 4307 bash --rcfile /dev/null /w/scripts/cr/critic-panel.sh --branch feat/rc"
mk_proc_argv 4308 bash --init-file /dev/null /w/scripts/cr/critic-panel.sh --branch feat/init
found "--init-file takes its filename" "pid 4308 critic-panel.sh --branch feat/init" \
  " 4308 bash --init-file /dev/null /w/scripts/cr/critic-panel.sh --branch feat/init"
found "spaced path with an earlier .sh word, argv unreadable" "pid 4309 critic-panel.sh --branch feat/dotsh" \
  " 4309 bash /srv/Work.sh Trees/scripts/cr/critic-panel.sh --branch feat/dotsh"
mk_proc_argv 5006 bash ./deploy scripts/cr/critic-panel.sh
mk_proc_argv 5007 bash /opt/deploy scripts/cr/critic-panel.sh
for row in \
  " 5007 bash /opt/deploy scripts/cr/critic-panel.sh" \
  " 5001 vim scripts/cr/critic-panel.sh" \
  " 5002 grep -n x scripts/cr/panel-first-pass.sh" \
  " 5003 claude --model m run bash scripts/cr/critic-panel.sh and report" \
  " 5004 bash /w/scripts/cr/test-critic-panel.sh" \
  " 5005 bash -c cd /w && ls scripts/cr/critic-panel.sh" \
  " 5006 bash ./deploy scripts/cr/critic-panel.sh"
do
  found "not a running panel:$row" "" "$row"
done
if PS_STUB_FAIL=1 review_panels_in_flight >/dev/null; then
  echo "FAIL: unreadable process list reads as no panel"; fail=1
else
  echo "ok: unreadable process list is reported"
fi
unset -f ps

export DRIFTFIX_BAT_DIR="$tmp/drift-none"

out=$(PIPELINE_BAT_DIR="$tmp/cad-empty" \
  GRAPHMAP_BAT_DIR="$tmp/graphmap-empty" QMD_CADENCE_BAT_DIR="$tmp/qmd-empty" report_cadence_stale 2>&1)
if [ -z "$out" ]; then echo "ok: cadence absent → silent"; else echo "FAIL: cadence absent not silent"; printf '%s\n' "$out"; fail=1; fi

mkdir -p "$tmp/cad-bat-current"
printf 'rem himmel-cadence-runner-format: %s\r\n' "$CADENCE_RUNNER_FORMAT_VERSION" \
  > "$tmp/cad-bat-current/pipeline-harvest.bat"
if ver=$(CADENCE_RUNNER_PLATFORM_OS=windows cadence_runner_stamp "$tmp/cad-bat-current"); then
  echo "FAIL: retired-format probe unexpectedly armed (got '$ver')"; fail=1
else
  echo "ok: retired-format-only directory is not armed"
fi

if ver=$(CADENCE_RUNNER_PLATFORM_OS=linux cadence_runner_stamp "$tmp/cad-bat-current" 2>&1); then
  echo "FAIL: Linux-platform probe unexpectedly saw the dormant .bat twin (got '$ver')"; fail=1
else
  echo "ok: Linux-platform probe ignores the dormant .bat twin (not armed)"
fi

mkdir -p "$tmp/cad-stale"
printf '#!/bin/sh\necho old\n' > "$tmp/cad-stale/pipeline-harvest.sh"
out=$(PIPELINE_BAT_DIR="$tmp/cad-stale" \
  GRAPHMAP_BAT_DIR="$tmp/graphmap-empty" QMD_CADENCE_BAT_DIR="$tmp/qmd-empty" report_cadence_stale 2>&1)
check "stale pipeline cadence nudged (message)" "pipeline-cadence runners are STALE" "$out"
check "stale pipeline cadence nudged (rearm hint)" "bash scripts/luna/pipeline-cadence.sh arm --force" "$out"

mkdir -p "$tmp/cad-graphmap-stale"
printf '#!/bin/sh\n# himmel-cadence-runner-format: %s\necho old\n' "$((CADENCE_RUNNER_FORMAT_VERSION - 1))" \
  > "$tmp/cad-graphmap-stale/graphmap-himmel.sh"
out=$(PIPELINE_BAT_DIR="$tmp/cad-empty" \
  GRAPHMAP_BAT_DIR="$tmp/cad-graphmap-stale" QMD_CADENCE_BAT_DIR="$tmp/qmd-empty" report_cadence_stale 2>&1)
check "stale graphmap cadence nudged (message)" "graphmap-cadence runners are STALE" "$out"
check "stale graphmap cadence nudged (rearm hint)" "bash scripts/luna/graphmap-cadence.sh arm --rewrite-armed" "$out"

mkdir -p "$tmp/cad-current"
printf '#!/bin/sh\n# himmel-cadence-runner-format: %s\necho cur\n' "$CADENCE_RUNNER_FORMAT_VERSION" \
    > "$tmp/cad-current/pipeline-harvest.sh"
out=$(PIPELINE_BAT_DIR="$tmp/cad-current" \
  GRAPHMAP_BAT_DIR="$tmp/graphmap-empty" QMD_CADENCE_BAT_DIR="$tmp/qmd-empty" report_cadence_stale 2>&1)
if [ -z "$out" ]; then echo "ok: current cadence → silent"; else echo "FAIL: current cadence wrongly nudged"; printf '%s\n' "$out"; fail=1; fi

mkdir -p "$tmp/cad-steering-stale"
printf '#!/usr/bin/env bash\necho old\n' > "$tmp/cad-steering-stale/steering-cull-cadence.sh"
out=$(PIPELINE_BAT_DIR="$tmp/cad-empty" STEERING_CULL_RUNNER_DIR="$tmp/cad-steering-stale" \
  GRAPHMAP_BAT_DIR="$tmp/graphmap-empty" QMD_CADENCE_BAT_DIR="$tmp/qmd-empty" report_cadence_stale 2>&1)
check "stale steering-cull cadence nudged (message)" "steering-cull-cadence runners are STALE" "$out"
check "stale steering-cull cadence nudged (rearm hint)" "bash scripts/cleanup/steering-cull-cadence.sh arm --force --proposal-dir" "$out"

mkdir -p "$tmp/cad-clip-stale" "$tmp/clip-rearm/scripts/luna"
printf '#!/usr/bin/env bash\necho old\n' > "$tmp/cad-clip-stale/clip-relevance-cadence.sh"
printf '#!/usr/bin/env bash\ntouch %q\n' "$tmp/clip-arm-called" > "$tmp/clip-rearm/scripts/luna/clip-relevance-cadence.sh"
out=$(PIPELINE_BAT_DIR="$tmp/cad-empty" CLIP_RELEVANCE_RUNNER_DIR="$tmp/cad-clip-stale" \
  GRAPHMAP_BAT_DIR="$tmp/graphmap-empty" QMD_CADENCE_BAT_DIR="$tmp/qmd-empty" \
  HIMMEL_REARM_ROOT="$tmp/clip-rearm" report_cadence_stale apply 2>&1)
check "stale clip-relevance cadence nudged (message)" "clip-relevance-cadence runners are STALE" "$out"
check "stale clip-relevance cadence nudged (rearm hint)" "bash scripts/luna/clip-relevance-cadence.sh arm --force" "$out"
if [ -e "$tmp/clip-arm-called" ]; then echo "FAIL: update ran clip-relevance arm"; fail=1; fi

mkdir -p "$tmp/cad-malformed"
printf '#!/bin/sh\n# himmel-cadence-runner-format:\necho bad\n' > "$tmp/cad-malformed/pipeline-harvest.sh"
out=$(PIPELINE_BAT_DIR="$tmp/cad-malformed" \
  GRAPHMAP_BAT_DIR="$tmp/graphmap-empty" QMD_CADENCE_BAT_DIR="$tmp/qmd-empty" report_cadence_stale 2>&1)
check "malformed stamp → stale fallback (message)" "pipeline-cadence runners are STALE" "$out"
check "malformed stamp → stale fallback (rearm hint)" "bash scripts/luna/pipeline-cadence.sh arm --force" "$out"

mkdir -p "$tmp/cad-mixed"
printf '#!/bin/sh\n# himmel-cadence-runner-format: %s\necho cur\n' "$CADENCE_RUNNER_FORMAT_VERSION" \
  > "$tmp/cad-mixed/pipeline-harvest.sh"
printf '#!/bin/sh\n# himmel-cadence-runner-format: %s\necho old\n' "$((CADENCE_RUNNER_FORMAT_VERSION - 1))" \
  > "$tmp/cad-mixed/pipeline-health.sh"
ver=$(cadence_runner_stamp "$tmp/cad-mixed")
if [ "$ver" = "$((CADENCE_RUNNER_FORMAT_VERSION - 1))" ]; then echo "ok: mixed versions → minimum wins"; else echo "FAIL: mixed-version probe got '$ver'"; fail=1; fi
out=$(PIPELINE_BAT_DIR="$tmp/cad-mixed" \
  GRAPHMAP_BAT_DIR="$tmp/graphmap-empty" QMD_CADENCE_BAT_DIR="$tmp/qmd-empty" report_cadence_stale 2>&1)
check "mixed-version cadence nudged" "pipeline-cadence runners are STALE" "$out"

mkdir -p "$tmp/cad-platform-twin"
printf 'rem himmel-cadence-runner-format: %s\r\n' "$((CADENCE_RUNNER_FORMAT_VERSION - 1))" \
  > "$tmp/cad-platform-twin/pipeline-harvest.bat"
printf '#!/bin/sh\n# himmel-cadence-runner-format: %s\necho cur\n' "$CADENCE_RUNNER_FORMAT_VERSION" \
  > "$tmp/cad-platform-twin/pipeline-harvest.sh"
ver=$(CADENCE_RUNNER_PLATFORM_OS=linux cadence_runner_stamp "$tmp/cad-platform-twin")
if [ "$ver" = "$CADENCE_RUNNER_FORMAT_VERSION" ]; then echo "ok: Linux probe reads only the .sh twin (dormant .bat ignored)"; else echo "FAIL: Linux probe pinned by dormant .bat twin (got '$ver')"; fail=1; fi
out=$(CADENCE_RUNNER_PLATFORM_OS=linux PIPELINE_BAT_DIR="$tmp/cad-platform-twin" \
  GRAPHMAP_BAT_DIR="$tmp/graphmap-empty" QMD_CADENCE_BAT_DIR="$tmp/qmd-empty" report_cadence_stale 2>&1)
if [ -z "$out" ]; then echo "ok: pipeline platform-twin fixture → no STALE line on Linux"; else echo "FAIL: pipeline platform-twin fixture wrongly nudged on Linux"; printf '%s\n' "$out"; fail=1; fi

ver=$(CADENCE_RUNNER_PLATFORM_OS=windows cadence_runner_stamp "$tmp/cad-platform-twin")
if [ "$ver" = "$CADENCE_RUNNER_FORMAT_VERSION" ]; then echo "ok: retired platform override cannot select the .bat twin"; else echo "FAIL: retired platform override changed the POSIX stamp to '$ver'"; fail=1; fi

uh=$(USERPROFILE='' HOME="$tmp/fake-home" cadence_user_home)
if [ "$uh" = "$tmp/fake-home" ]; then echo "ok: cadence_user_home falls back to HOME"; else echo "FAIL: cadence_user_home got '$uh'"; fail=1; fi

rr="$tmp/rearm-root"; mkdir -p "$rr/scripts/luna" "$rr/scripts/cleanup" "$rr/scripts/upstreams" "$rr/scripts/graphify"
for s in luna/pipeline-cadence luna/graphmap-cadence luna/qmd-cadence upstreams/upstream-watch-cadence graphify/graph-choices-cadence cleanup/steering-cull-cadence upstreams/drift-fix-cadence; do
  printf '#!/usr/bin/env bash\necho "%s $* [$#]" >> "%s/arm.log"\necho "stub ARMED"\n' "$s" "$rr" > "$rr/scripts/$s.sh"
done
mkdir -p "$tmp/rr-pipeline" "$tmp/rr-graphmap-absent" "$tmp/rr-qmd-absent"
printf '#!/bin/sh\n# himmel-cadence-runner-format: %s\necho old\n' "$((CADENCE_RUNNER_FORMAT_VERSION - 1))" > "$tmp/rr-pipeline/pipeline-harvest.sh"
rr_env() { HIMMEL_REARM_ROOT="$rr" PIPELINE_BAT_DIR="$tmp/rr-pipeline" GRAPHMAP_BAT_DIR="$tmp/rr-graphmap-absent" \
  QMD_CADENCE_BAT_DIR="$tmp/rr-qmd-absent" UPSTREAMWATCH_BAT_DIR="$tmp/rr-none" GRAPH_CHOICES_BAT_DIR="$tmp/rr-none" \
  STEERING_CULL_RUNNER_DIR="$tmp/rr-none" "$@"; }
: > "$rr/arm.log"
out=$(rr_env report_cadence_stale check 2>&1)
check "check mode still only nudges the stale pipeline cadence" "pipeline-cadence runners are STALE" "$out"
if [ ! -s "$rr/arm.log" ]; then echo "ok: check mode arms nothing"; else echo "FAIL: check mode ran an arm command"; cat "$rr/arm.log"; fail=1; fi
out=$(rr_env report_cadence_stale apply 2>&1)
check "pipeline with no readable settings falls back to the nudge" "pipeline-cadence runners are STALE" "$out"
if [ ! -s "$rr/arm.log" ]; then echo "ok: unreadable pipeline settings are not armed at defaults"; else echo "FAIL: pipeline armed without its settings"; cat "$rr/arm.log"; fail=1; fi
rrp="$tmp/rr-pipeline-full"; mkdir -p "$rrp"
stampP="$((CADENCE_RUNNER_FORMAT_VERSION - 1))"
# shellcheck disable=SC2016  # fixture runner text stays literal
printf '#!/bin/sh\n# himmel-cadence-runner-format: %s\n    cd /v/my-vault || { echo x; }\n    _nightly_step nightly-feeds /t/feed.mjs --vault /v/my-vault --cap 3\n_rc=0; /bin/claude --model m-harvest --permission-mode acceptEdits x ig-media-enrich\\ --limit\\ 7\\ --include-evidence.\\ Then\\ run\\ /x-media-enrich\\ --limit\\ 8\\ --include-evidence\n' "$stampP" > "$rrp/pipeline-harvest.sh"
printf '#!/bin/sh\n# himmel-cadence-runner-format: %s\n_nightly_step nightly-promote /t/p.mjs /v/my-vault --apply --limit 9 --no-telegram-digest\n_nightly_step nightly-actions /t/a.mjs --vault /v/my-vault --apply --limit 4\n_rc=0; /bin/claude --model m-synth --permission-mode acceptEdits x\n' "$stampP" > "$rrp/pipeline-synthesize.sh"
printf '#!/bin/sh\n# himmel-cadence-runner-format: %s\n_rc=0; /bin/claude --model m-health --permission-mode acceptEdits x\n' "$stampP" > "$rrp/pipeline-health.sh"
mkdir -p "$tmp/rr-crons"
printf '#!/bin/sh\ncat <<EOT\n45 01 * * * /x/f.sh # HIMMEL-Pipeline-FetchHealth\n00 09 * * * /x/h.sh # HIMMEL-Pipeline-Harvest\n08 08 * * * /x/s.sh # HIMMEL-Pipeline-Synthesize\n30 09 * * 3 /x/l.sh # HIMMEL-Pipeline-Health\n05 03 * * * /x/q.sh # HIMMEL-Qmd-Reindex\n09 08 * * * /x/u.sh # HIMMEL-UpstreamWatch\n40 09 * * * /x/g.sh # HIMMEL-GraphChoices\nEOT\n' > "$tmp/rr-crons/crontab"; chmod +x "$tmp/rr-crons/crontab"
: > "$rr/arm.log"
out=$(PIPELINE_CRONTAB="$tmp/rr-crons/crontab" PIPELINE_BAT_DIR="$rrp" HIMMEL_REARM_ROOT="$rr" GRAPHMAP_BAT_DIR="$tmp/rr-none" QMD_CADENCE_BAT_DIR="$tmp/rr-none" \
  UPSTREAMWATCH_BAT_DIR="$tmp/rr-none" GRAPH_CHOICES_BAT_DIR="$tmp/rr-none" STEERING_CULL_RUNNER_DIR="$tmp/rr-none" report_cadence_stale apply 2>&1)
check "stale armed pipeline cadence is re-armed (one line)" "pipeline-cadence runners were STALE" "$out"
check "pipeline re-armed with its own non-default settings, zero-padded 08/09 intact" \
  "luna/pipeline-cadence arm --force --fetch-health-time 01:45 --harvest-time 09:00 --synth-time 08:08 --health-day WED --health-time 09:30 --harvest-model m-harvest --synth-model m-synth --health-model m-health --feed-cap 3 --promote-limit 9 --actions-limit 4 --ig-limit 7 --x-media-limit 8 --vault /v/my-vault" "$(cat "$rr/arm.log")"
if [ "$(wc -l < "$rr/arm.log")" -eq 1 ]; then echo "ok: unarmed graphmap/qmd/others were not armed"; else echo "FAIL: apply armed an unarmed cadence"; cat "$rr/arm.log"; fail=1; fi
sed '/ # HIMMEL-Pipeline-/s/^/#2520# /' "$tmp/rr-crons/crontab" > "$tmp/rr-crons/paused"; chmod +x "$tmp/rr-crons/paused"
: > "$rr/arm.log"
out=$(PIPELINE_CRONTAB="$tmp/rr-crons/paused" rr_env report_cadence_stale apply 2>&1)
check "stale job warns before reactivating a paused schedule" "paused on purpose in the crontab" "$out"
if [ -s "$rr/arm.log" ]; then echo "FAIL: a paused cadence was re-armed"; fail=1; fi
synth_rearm() {
  local f
  for f in harvest synthesize health; do
    sed "s/^\(# himmel-cadence-runner-format:\).*/\1 $1/" "$rrp/pipeline-$f.sh" > "$tmp/rr-synth.tmp" && cat "$tmp/rr-synth.tmp" > "$rrp/pipeline-$f.sh"
  done
  printf '#!/bin/sh\ncat <<EOT\n45 01 * * * /x/f.sh # HIMMEL-Pipeline-FetchHealth\n00 02 * * * /x/h.sh # HIMMEL-Pipeline-Harvest\n%s * * * /x/s.sh # HIMMEL-Pipeline-Synthesize\n00 04 * * 0 /x/l.sh # HIMMEL-Pipeline-Health\nEOT\n' "$2" > "$tmp/rr-crons/crontab-synth"
  chmod +x "$tmp/rr-crons/crontab-synth"
  PIPELINE_CRONTAB="$tmp/rr-crons/crontab-synth" _pipeline_rearm_args "$rrp" | grep -A1 -x -- --synth-time | tail -1
}
check "03:00 chosen after the default moved is kept" "^03:00$" "$(synth_rearm 34 '00 03')"
check "synthesize still at the old 03:00 default moves to 03:05" "^03:05$" "$(synth_rearm 33 '00 03' 2>"$tmp/synth-warning")"
check "old schedule migration explains how to restore a deliberate 03:00" "03:00 to 03:05.*--synth-time 03:00" "$(cat "$tmp/synth-warning")"
check "synthesize at an operator-chosen 03:45 is kept" "^03:45$" "$(synth_rearm 30 '45 03')"
mkdir -p "$tmp/rr-qmd" "$tmp/rr-up" "$tmp/rr-gc"
printf '#!/bin/sh\n# himmel-cadence-runner-format: 1\n' > "$tmp/rr-qmd/qmd-reindex.sh"
printf '#!/bin/sh\n# himmel-cadence-runner-format: 1\n' > "$tmp/rr-up/upstream-watch.sh"
printf '#!/bin/sh\n# himmel-cadence-runner-format: 1\n' > "$tmp/rr-gc/graph-choices.sh"
: > "$rr/arm.log"
out=$(QMD_CADENCE_CRONTAB="$tmp/rr-crons/crontab" UPSTREAMWATCH_CRONTAB="$tmp/rr-crons/crontab" GRAPH_CHOICES_CRONTAB="$tmp/rr-crons/crontab" \
  PIPELINE_BAT_DIR="$tmp/rr-none" HIMMEL_REARM_ROOT="$rr" GRAPHMAP_BAT_DIR="$tmp/rr-none" QMD_CADENCE_BAT_DIR="$tmp/rr-qmd" \
  UPSTREAMWATCH_BAT_DIR="$tmp/rr-up" GRAPH_CHOICES_BAT_DIR="$tmp/rr-gc" STEERING_CULL_RUNNER_DIR="$tmp/rr-none" report_cadence_stale apply 2>&1)
check "qmd re-armed at its own time" "luna/qmd-cadence arm --force --time 03:05" "$(cat "$rr/arm.log")"
check "upstream-watch re-armed at its own zero-padded 08:09" "upstreams/upstream-watch-cadence arm --force --time 08:09" "$(cat "$rr/arm.log")"
check "graph-choices re-armed at its own time" "graphify/graph-choices-cadence arm --force --time 09:40" "$(cat "$rr/arm.log")"
printf '#!/bin/sh\necho "17 * * * * /x/q.sh # HIMMEL-Qmd-Reindex"\n' > "$tmp/rr-crons/crontab-hourly"; chmod +x "$tmp/rr-crons/crontab-hourly"
: > "$rr/arm.log"
out=$(QMD_CADENCE_CRONTAB="$tmp/rr-crons/crontab-hourly" PIPELINE_BAT_DIR="$tmp/rr-none" HIMMEL_REARM_ROOT="$rr" GRAPHMAP_BAT_DIR="$tmp/rr-none" QMD_CADENCE_BAT_DIR="$tmp/rr-qmd" \
  UPSTREAMWATCH_BAT_DIR="$tmp/rr-none" GRAPH_CHOICES_BAT_DIR="$tmp/rr-none" STEERING_CULL_RUNNER_DIR="$tmp/rr-none" report_cadence_stale apply 2>&1)
check "qmd armed --hourly falls back to the nudge" "qmd-cadence runners are STALE" "$out"
if [ ! -s "$rr/arm.log" ]; then echo "ok: hourly qmd is not re-armed at the daily default"; else echo "FAIL: hourly qmd re-armed"; cat "$rr/arm.log"; fail=1; fi
printf '#!/bin/sh\ncat <<EOT\n45 01 * * * /x/f.sh # HIMMEL-Pipeline-FetchHealth\n00 09 * * 2 /x/h.sh # HIMMEL-Pipeline-Harvest\n08 08 * * * /x/s.sh # HIMMEL-Pipeline-Synthesize\n30 09 * * 3 /x/l.sh # HIMMEL-Pipeline-Health\nEOT\n' > "$tmp/rr-crons/crontab-weekly"; chmod +x "$tmp/rr-crons/crontab-weekly"
: > "$rr/arm.log"
out=$(PIPELINE_CRONTAB="$tmp/rr-crons/crontab-weekly" PIPELINE_BAT_DIR="$rrp" HIMMEL_REARM_ROOT="$rr" GRAPHMAP_BAT_DIR="$tmp/rr-none" QMD_CADENCE_BAT_DIR="$tmp/rr-none" \
  UPSTREAMWATCH_BAT_DIR="$tmp/rr-none" GRAPH_CHOICES_BAT_DIR="$tmp/rr-none" STEERING_CULL_RUNNER_DIR="$tmp/rr-none" report_cadence_stale apply 2>&1)
check "pipeline harvest armed on a weekday falls back to the nudge" "pipeline-cadence runners are STALE" "$out"
if [ ! -s "$rr/arm.log" ]; then echo "ok: weekly harvest is not re-armed as daily"; else echo "FAIL: weekly harvest re-armed"; cat "$rr/arm.log"; fail=1; fi
mkdir -p "$tmp/rr-steer" "$tmp/rr-cronstub"
# shellcheck disable=SC2016  # the fixture runner's own $log stays literal
printf '#!/usr/bin/env bash\n# himmel-cadence-runner-format: %s\nlog=x\nexport STEERING_CULL_BACKEND=claude-cli\nbash /r/steering-cull-cadence.sh run --repo /r --proposal-dir /p/dir --chief chief-a >> "$log" 2>&1\n' "$((CADENCE_RUNNER_FORMAT_VERSION - 1))" > "$tmp/rr-steer/steering-cull-cadence.sh"
printf '#!/bin/sh\necho "30 6 * * 3 \\"/x/steering-cull-cadence.sh\\" # HIMMEL-SteeringCull"\n' > "$tmp/rr-cronstub/crontab"; chmod +x "$tmp/rr-cronstub/crontab"
: > "$rr/arm.log"
out=$(PIPELINE_BAT_DIR="$tmp/rr-none" HIMMEL_REARM_ROOT="$rr" GRAPHMAP_BAT_DIR="$tmp/rr-none" QMD_CADENCE_BAT_DIR="$tmp/rr-none" \
  UPSTREAMWATCH_BAT_DIR="$tmp/rr-none" GRAPH_CHOICES_BAT_DIR="$tmp/rr-none" STEERING_CULL_RUNNER_DIR="$tmp/rr-steer" \
  STEERING_CULL_CRONTAB="$tmp/rr-cronstub/crontab" report_cadence_stale apply 2>&1)
check "steering-cull re-armed with its proposal dir, schedule, chief and backend" \
  "cleanup/steering-cull-cadence arm --force --proposal-dir /p/dir --day 3 --time 06:30 --chief chief-a --backend claude-cli" "$(cat "$rr/arm.log")"
# shellcheck disable=SC2016  # the fixture runner's own $log stays literal
printf '#!/usr/bin/env bash\n# himmel-cadence-runner-format: %s\nlog=x\nexport STEERING_CULL_BACKEND=claude-cli\nbash /r/steering-cull-cadence.sh run --repo /r --proposal-dir /p/my\\ dir --chief chief-a >> "$log" 2>&1\n' "$((CADENCE_RUNNER_FORMAT_VERSION - 1))" > "$tmp/rr-steer/steering-cull-cadence.sh"
: > "$rr/arm.log"
out=$(PIPELINE_BAT_DIR="$tmp/rr-none" HIMMEL_REARM_ROOT="$rr" GRAPHMAP_BAT_DIR="$tmp/rr-none" QMD_CADENCE_BAT_DIR="$tmp/rr-none" \
  UPSTREAMWATCH_BAT_DIR="$tmp/rr-none" GRAPH_CHOICES_BAT_DIR="$tmp/rr-none" STEERING_CULL_RUNNER_DIR="$tmp/rr-steer" \
  STEERING_CULL_CRONTAB="$tmp/rr-cronstub/crontab" report_cadence_stale apply 2>&1)
check "steering-cull proposal dir with a space stays one argument" "steering-cull-cadence arm --force --proposal-dir /p/my dir --day 3 --time 06:30 --chief chief-a --backend claude-cli \[12\]" "$(cat "$rr/arm.log")"
printf '#!/bin/sh\necho "09 08 * * 3 \\"/x/steering-cull-cadence.sh\\" # HIMMEL-SteeringCull"\n' > "$tmp/rr-cronstub/crontab"
: > "$rr/arm.log"
out=$(PIPELINE_BAT_DIR="$tmp/rr-none" HIMMEL_REARM_ROOT="$rr" GRAPHMAP_BAT_DIR="$tmp/rr-none" QMD_CADENCE_BAT_DIR="$tmp/rr-none" \
  UPSTREAMWATCH_BAT_DIR="$tmp/rr-none" GRAPH_CHOICES_BAT_DIR="$tmp/rr-none" STEERING_CULL_RUNNER_DIR="$tmp/rr-steer" \
  STEERING_CULL_CRONTAB="$tmp/rr-cronstub/crontab" report_cadence_stale apply 2>&1)
check "steering-cull zero-padded 08:09 is not read as octal" "steering-cull-cadence arm --force --proposal-dir /p/my dir --day 3 --time 08:09" "$(cat "$rr/arm.log")"
rm -f "$tmp/rr-steer/steering-cull-cadence.sh"; printf '#!/usr/bin/env bash\n# himmel-cadence-runner-format: 1\nunreadable\n' > "$tmp/rr-steer/steering-cull-cadence.sh"
: > "$rr/arm.log"
out=$(PIPELINE_BAT_DIR="$tmp/rr-none" HIMMEL_REARM_ROOT="$rr" GRAPHMAP_BAT_DIR="$tmp/rr-none" QMD_CADENCE_BAT_DIR="$tmp/rr-none" \
  UPSTREAMWATCH_BAT_DIR="$tmp/rr-none" GRAPH_CHOICES_BAT_DIR="$tmp/rr-none" STEERING_CULL_RUNNER_DIR="$tmp/rr-steer" \
  STEERING_CULL_CRONTAB="$tmp/rr-cronstub/crontab" report_cadence_stale apply 2>&1)
check "steering-cull with an unreadable runner falls back to the nudge" "steering-cull-cadence runners are STALE" "$out"
if [ ! -s "$rr/arm.log" ]; then echo "ok: unreadable steering-cull runner is not armed blind"; else echo "FAIL: steering-cull armed without its proposal dir"; fail=1; fi

mkdir -p "$tmp/rr-drift"
printf '#!/bin/sh\n# himmel-cadence-runner-format: 1\n    /bin/claude --model opus do\\ it < /dev/null\n' > "$tmp/rr-drift/drift-fix.sh"
printf '#!/bin/sh\ncat <<EOT\n15 06 * * * /x/d.sh # HIMMEL-DriftFix\n09 08 * * * /x/r.sh # HIMMEL-ForkResync\nEOT\n' > "$tmp/rr-crons/crontab-drift"; chmod +x "$tmp/rr-crons/crontab-drift"
drift_env() { HIMMEL_REARM_ROOT="$rr" PIPELINE_BAT_DIR="$tmp/rr-none" GRAPHMAP_BAT_DIR="$tmp/rr-none" QMD_CADENCE_BAT_DIR="$tmp/rr-none" \
  UPSTREAMWATCH_BAT_DIR="$tmp/rr-none" GRAPH_CHOICES_BAT_DIR="$tmp/rr-none" STEERING_CULL_RUNNER_DIR="$tmp/rr-none" \
  DRIFTFIX_BAT_DIR="$tmp/rr-drift" DRIFTFIX_CRONTAB="$tmp/rr-crons/crontab-drift" "$@"; }
: > "$rr/arm.log"
out=$(drift_env report_cadence_stale check 2>&1)
check "stale drift-fix cadence is named" "drift-fix-cadence runners are STALE" "$out"
check "stale drift-fix cadence gets a re-arm hint" "bash scripts/upstreams/drift-fix-cadence.sh arm --force" "$out"
out=$(drift_env report_cadence_stale apply 2>&1)
check "drift-fix re-armed with its own times and model" "upstreams/drift-fix-cadence arm --force --time 06:15 --resync-time 08:09 --model opus" "$(cat "$rr/arm.log")"
printf '#!/bin/sh\necho "# 15 06 * * * /x/d.sh # HIMMEL-DriftFix"\necho "09 08 * * * /x/r.sh # HIMMEL-ForkResync"\n' > "$tmp/rr-crons/crontab-drift"
: > "$rr/arm.log"
out=$(drift_env report_cadence_stale apply 2>&1)
check "a commented drift-fix row leaves the stale runner for manual review" "drift-fix-cadence runners are STALE" "$out"
if [ ! -s "$rr/arm.log" ]; then echo "ok: a disabled drift-fix stays off"; else echo "FAIL: drift-fix was re-armed despite the commented row"; fail=1; fi
printf '#!/bin/sh\necho "15 06 * * * /x/d.sh # HIMMEL-DriftFix"\n' > "$tmp/rr-crons/crontab-drift"
: > "$rr/arm.log"
out=$(drift_env report_cadence_stale apply 2>&1)
check "drift-fix with one entry missing falls back to the nudge" "drift-fix-cadence runners are STALE" "$out"
if [ ! -s "$rr/arm.log" ]; then echo "ok: half-read drift-fix is not re-armed"; else echo "FAIL: drift-fix re-armed without both times"; cat "$rr/arm.log"; fail=1; fi
printf '#!/bin/sh\n# himmel-cadence-runner-format: %s\n' "$CADENCE_RUNNER_FORMAT_VERSION" > "$tmp/rr-drift/drift-fix.sh"
out=$(drift_env report_cadence_stale check 2>&1)
if [ -z "$out" ]; then echo "ok: current drift-fix cadence → silent"; else echo "FAIL: current drift-fix cadence wrongly nudged"; printf '%s\n' "$out"; fail=1; fi

if [ "$fail" -eq 0 ]; then
  echo "PASS: himmel-update library smoke test"
else
  echo "FAILED"; exit 1
fi
