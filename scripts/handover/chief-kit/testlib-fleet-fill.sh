#!/usr/bin/env bash
# shellcheck disable=SC2034,SC2153,SC2129,SC2016,SC2119,SC2120,SC2086
# Promise: the fleet fill's suites share one base fixture (bucket, pool listing, record, chief doc, manifests and stub commands) that spells neither the record's path nor its variable.

TAB="$(printf '\t')"
FF_T() { local IFS="$TAB"; printf '%s' "$*"; }

ff_env_reset() { FF_ENV=("HIMMEL_FILL_FIXTURE=1"); }
ff_env() { FF_ENV+=("$@"); }

ff_setup() {
    FF_B="$WORK/b"; FF_MIRROR="$WORK/mirror"; FF_STUBS="$WORK/stubs"; FF_HOME="$WORK/home"; FF_HO="$WORK/ho"
    mkdir -p "$FF_B" "$FF_MIRROR" "$FF_STUBS" "$FF_HOME" "$FF_HO" "$WORK/scratch"
    FF_DOC="$FF_B/chief.md"; FF_MAN="$FF_B/chief.fleet.json"; FF_SCMAN="$FF_B/sc9.fleet.json"; FF_SCDOC="$FF_B/sc9.md"
    FF_LEDGER="$FF_B/fill-ledger.jsonl"; FF_LOCK="$FF_B/.fleet-fill.lock"; FF_LOG="$WORK/calls.log"; FF_CLOCK="$WORK/clock"
    FF_LISTING="$WORK/listing"; FF_POOL_LOG="$WORK/pool.log"
    ff_env_reset
    FF_REC="$(env -i HOME="$FF_HOME" PATH="$PATH" HANDOVER_DIR="$FF_HO" USER_SLUG=tester bash "$HERE/priority.sh" path)"
    mkdir -p "$(dirname "$FF_REC")"
    ff_stubs
    ff_record
    ff_pool_base
    ff_manifests
    ff_doc
    ff_fleet 22
    ff_slots 5 6
    ff_route_default
    : > "$FF_LEDGER"
    printf '{"schema":1,"target":40}\n' > "$FF_B/fleet-control.json"
    printf '[]\n' > "$FF_B/focus-chains.json"
}

ff_record() {
    local ov pb b i
    ov='{"kind":"emergency","title":"Stop the burn","opened":"2026-12-02","buckets":[{"id":"ov-a","title":"A","waves":[["ACME-101","ACME-102"],["ACME-103"]]},{"id":"ov-b","title":"B","waves":[["ACME-104"]]}]}'
    pb=""; i=1
    for b in pa pb pc pd pe pf; do
        pb="$pb${pb:+,}{\"id\":\"$b\",\"title\":\"${b}\",\"waves\":[[\"ACME-2${i}1\"],[\"ACME-2${i}2\"]]}"
        i=$((i + 1))
    done
    printf '{"plan":{"buckets":[%s]},"overlay":%s}\n' "$pb" "$ov" > "$WORK/cand.json"
    python3 -I - "$HERE" "$FF_REC" "$WORK/cand.json" <<'PYEOF'
import json, sys
sys.path.insert(0, sys.argv[1])
import fill_order as fo
cand = json.load(open(sys.argv[3], encoding='utf-8'))
rec = {'rev': 1, 'prev': '', 'confirm': fo.confirm_code(0, cand), 'at': '2026-12-10T00:00:00Z', 'by': 'tester', 'decision': 1,
       'words': 'fixture order', 'yes': 'yes', 'plan': cand['plan'], 'overlay': cand['overlay']}
open(sys.argv[2], 'w', encoding='utf-8').write(json.dumps(rec, separators=(',', ':'), ensure_ascii=False) + '\n')
PYEOF
    FF_FO="# fill-order r1 $FF_REC overlay=emergency"
}

ff_row() { FF_T "${3:-LOCAL}" "$1" High v1.0.1 "title of $1" "files=$2"; }
ff_pool_base() {
    local keys="101 102 103 104" i n
    for i in 1 2 3 4 5 6; do keys="$keys 2${i}1 2${i}2"; done
    n=301
    while [ "$n" -le 324 ]; do keys="$keys $n"; n=$((n + 1)); done
    FF_KEYS="$keys"
    ff_pool_write $keys
    for n in $keys; do ff_mirror_one "ACME-$n"; done
}
ff_pool_write() {
    local n
    {
        printf '# source mirror_age_min=4\n'
        for n in "$@"; do ff_row "ACME-$n" "scripts/f-$n.sh"; printf '\n'; done
        for n in "$@"; do printf '# why ACME-%s listed LOCAL tier 1\n' "$n"; done
        printf '%s\n' "$FF_FO"
    } > "$FF_LISTING"
}
ff_pool_raw() { { printf '# source mirror_age_min=4\n'; printf '%s\n' "$@"; printf '%s\n' "$FF_FO"; } > "$FF_LISTING"; }
ff_mirror_one() {
    printf -- '---\nkey: "%s"\ntype: "%s"\nstatus: "To Do"\n---\n# %s: title of %s\n\nbody\n' "$1" "${2:-Task}" "$1" "$1" > "$FF_MIRROR/$1.md"
}

ff_manifests() {
    printf '{"schema":1,"workers":[]}\n' > "$FF_MAN"
    printf '{"schema":1,"workers":[]}\n' > "$FF_SCMAN"
    : > "$FF_SCDOC"
}
ff_manifest_row() {
    local f="$1" key="$2" label="$3" lane="${4:-t3}" thread="${5:-pending}" tmp
    tmp="$f.tmp"
    jq -c --arg k "$key" --arg l "$label" --arg lane "$lane" --arg t "$thread" --arg d "$FF_B/$key-$label.md" \
        '.workers += [{label:$l, doc:$d, lane:$lane, t3_thread:$t}]' "$f" > "$tmp" && cat "$tmp" > "$f" && rm -f "$tmp"
}

ff_doc() {
    {
        printf '# chief\n\n## Live state\n\nworkers: none\n'
        printf 'subchief: sc9 slots=6 doc=%s\n' "$FF_SCDOC"
        [ "$#" -eq 0 ] || printf '%s\n' "$@"
        printf '\n## Log\n\n- nothing\n'
    } > "$FF_DOC"
}
ff_doc_plain() {
    {
        printf '# chief\n\n## Live state\n\nworkers: none\n'
        [ "$#" -eq 0 ] || printf '%s\n' "$@"
        printf '\n## Log\n\n- nothing\n'
    } > "$FF_DOC"
}
ff_subdoc() { { printf '# sc9\n\n## Live state\n\nworkers: none\n'; [ "$#" -eq 0 ] || printf '%s\n' "$@"; printf '\n'; } > "$FF_SCDOC"; }

ff_fleet() {
    local s="$1" t="${2:-40}" m="${3:-active}" o
    o=$((t - s))
    printf 'bank-preflight: FLEET native=0 claudex=0 openrouter=0 reserved=0 t3=11 pending=0 ciwait=4 held=2 mode=%s occupied=%s/%s slack=%s total=%s/%s\n' "$m" "$o" "$t" "$s" "$o" "$t" > "$WORK/fleet.line"
}
ff_fleet_raw() { printf '%s\n' "$1" > "$WORK/fleet.line"; }

ff_slots() {
    local own="$1" sub="$2" i
    shift 2
    {
        i=0; while [ "$i" -lt "$own" ]; do printf 'occupied\t%s\t%s\t%s\t%s\t\n' "$FF_MAN" "$FF_B/ACME-9$i.md" "thr-$i" "ACME-9$i"; i=$((i + 1)); done
        i=0; while [ "$i" -lt "$sub" ]; do printf 'occupied\t%s\t%s\t%s\t%s\t\n' "$FF_SCMAN" "$FF_B/ACME-8$i.md" "sthr-$i" "ACME-8$i"; i=$((i + 1)); done
        for i in "$@"; do printf '%s\n' "$i"; done
        printf 'slots t3=%s pending=0 ciwait=4 held=2 idle=0\n' "$((own + sub))"
    } > "$WORK/slots.out"
}
ff_slot_row() { printf '%s\t%s\t%s\t%s\t%s\t' "$1" "$FF_MAN" "$FF_B/$2-N1.md" "thr-$2" "$2"
}

ff_route_default() {
    printf '{"route_id":"r1","rule":"W2","model":"claude-sonnet-5-5","effort":"high","lane":"sonnet","provider":"anthropic"}\n' > "$FF_STUBS/ask-build.json"
    printf '{"route_id":"r1","rule":"W5","model":"claude-opus-5-5","effort":"high","lane":"opus","provider":"anthropic"}\n' > "$FF_STUBS/ask-design.json"
    rm -f "$FF_STUBS"/ask-*.nofiles.json "$FF_STUBS/refuse-keys" "$FF_STUBS/verify-ok" "$FF_STUBS/ask-rc"
}

ff_stubs() {
    cat > "$FF_STUBS/preflight.sh" <<'EOF'
#!/usr/bin/env bash
{ printf 'preflight DOC=%s MAN=%s LAUNCH=%s\n' "${FLEET_LAUNCH_DOC-unset}" "${FLEET_LAUNCH_MANIFEST-unset}" "${CADENCE_USAGE_LAUNCH-unset}"
  if [ -n "${FF_LOCKFILE:-}" ] && [ -r "$FF_LOCKFILE" ]; then read -r pid < "$FF_LOCKFILE"; printf 'lockpid=%s\n' "$pid"; fi; } >> "$FF_CALLS" # read-sink-ok: a fixture path the suite itself created under its own scratch dir, never agent input
printf '%s\n' "${FF_VERDICT:-PROCEED}"
while IFS= read -r l || [ -n "$l" ]; do printf '%s\n' "$l"; done < "$FF_FLEETLINE" # read-sink-ok: a fixture path the suite itself created under its own scratch dir, never agent input
exit "${FF_PREFLIGHT_RC:-0}"
EOF
    cat > "$FF_STUBS/route.sh" <<'EOF'
#!/usr/bin/env bash
{ printf 'route'; printf ' %s' "$@"; printf '\n'; } >> "$FF_CALLS"
verb="$1"; shift
kind=""; ticket=""; files=0; effort=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        --kind) kind="$2"; shift 2 ;; --ticket) ticket="$2"; shift 2 ;; --files) files=1; shift 2 ;;
        --effort) effort="$2"; shift 2 ;; --route-line) kind="${2#ROUTE: }"; shift 2 ;; *) shift ;;
    esac
done
dir="$FF_STUBS"
if [ "$verb" = verify ]; then
    ok=" low medium high xhigh max "
    [ ! -r "$dir/verify-ok" ] || { read -r ok < "$dir/verify-ok"; ok=" $ok "; }
    case "$ok" in *" $effort "*) printf '{"ok":true}\n'; exit 0 ;; *) printf '{"ok":false}\n'; exit 1 ;; esac
fi
if [ -r "$dir/refuse-keys" ]; then
    while IFS= read -r k; do
        if [ "$k" = "$ticket" ]; then printf '{"refusal":"no-lane","next":"use another lane for %s"}\n' "$k"; exit 3; fi
    done < "$dir/refuse-keys"
fi
f="$dir/ask-$kind.json"
[ "$files" = 1 ] || [ ! -r "$dir/ask-$kind.nofiles.json" ] || f="$dir/ask-$kind.nofiles.json"
[ ! -r "$dir/ask-rc" ] || { read -r rc < "$dir/ask-rc"; if [ "$rc" != 0 ]; then printf '{"refusal":"no-route","next":"ask the chief"}\n'; exit "$rc"; fi; }
while IFS= read -r l || [ -n "$l" ]; do printf '%s\n' "$l"; done < "$f" # read-sink-ok: a fixture path the suite itself created under its own scratch dir, never agent input
EOF
    cat > "$FF_STUBS/worktree.sh" <<'EOF'
#!/usr/bin/env bash
{ printf 'worktree'; printf ' %s' "$@"; printf '\n'; } >> "$FF_CALLS"
[ -z "${FF_WT_FAIL:-}" ] || exit 1
case "$1" in enabled) if [ -n "${FF_WT_DISABLED:-}" ]; then echo disabled; else echo enabled; fi ;; ceiling) printf '%s\n' "${FF_CEILING:-100}" ;; count) printf '%s\n' "${FF_COUNT:-0}" ;; *) exit 2 ;; esac
EOF
    cat > "$FF_STUBS/slots.sh" <<'EOF'
#!/usr/bin/env bash
{ printf 'slots'; printf ' %s' "$@"; printf '\n'; } >> "$FF_CALLS"
while IFS= read -r l || [ -n "$l" ]; do printf '%s\n' "$l"; done < "$FF_SLOTSOUT" # read-sink-ok: a fixture path the suite itself created under its own scratch dir, never agent input
exit "${FF_SLOTS_RC:-0}"
EOF
    cat > "$FF_STUBS/threads.sh" <<'EOF'
#!/usr/bin/env bash
{ printf 'threads'; printf ' %s' "$@"; printf '\n'; } >> "$FF_CALLS"
[ -z "${FF_THREADS_FILE:-}" ] || while IFS= read -r l || [ -n "$l" ]; do printf '%s\n' "$l"; done < "$FF_THREADS_FILE" # read-sink-ok: a fixture path the suite itself created under its own scratch dir, never agent input
EOF
    cat > "$FF_STUBS/holds.sh" <<'EOF'
#!/usr/bin/env bash
{ printf 'holds'; printf ' %s' "$@"; printf '\n'; } >> "$FF_CALLS"
[ "$1" = read ] || exit 0
[ -z "${FF_HOLDS_RC:-}" ] || exit "$FF_HOLDS_RC"
shift; from=""
while [ "$#" -gt 0 ]; do case "$1" in --paths-from) from="$2"; shift 2 ;; *) shift ;; esac; done
[ -n "${FF_HOLDS_TSV:-}" ] && [ -r "${FF_HOLDS_TSV}" ] || exit 0
wants="$(cat "$from")"
while IFS= read -r row || [ -n "$row" ]; do
    p="${row%%	*}"
    case "
$wants
" in *"
$p
"*) printf '%s\n' "$row" ;; esac
done < "$FF_HOLDS_TSV" # read-sink-ok: a fixture path the suite itself created under its own scratch dir, never agent input
EOF
    cat > "$FF_STUBS/checkname.sh" <<'EOF'
#!/usr/bin/env bash
{ printf 'checkname'; printf ' %s' "$@"; printf '\n'; } >> "$FF_CALLS"
case "$2" in *"${FF_BADNAME:-@@none@@}"*) printf 'ERR new-worktree: branch %s refused by the stub\n' "$2" >&2; exit 1 ;; esac
exit 0
EOF
    cat > "$FF_STUBS/record.sh" <<'EOF'
#!/usr/bin/env bash
{ printf 'CALLED %s' "${0##*/}"; printf ' %s' "$@"; printf '\n'; } >> "$FF_CALLS"
exit 0
EOF
    cat > "$FF_STUBS/pool.sh" <<'EOF'
#!/usr/bin/env bash
{ printf 'ARGS'; printf ' %s' "$@"; printf '\n'; } >> "$FF_POOLLOG"
[ -z "${POOL_SLEEP:-}" ] || sleep "$POOL_SLEEP"
while IFS= read -r l || [ -n "$l" ]; do printf '%s\n' "$l"; done < "$FF_LISTING"
exit "${POOL_RC:-0}"
EOF
}

ff_wire() {
    ff_env_reset
    ff_env "FF_CALLS=$FF_LOG" "FF_STUBS=$FF_STUBS" "FF_FLEETLINE=$WORK/fleet.line" "FF_SLOTSOUT=$WORK/slots.out" "FF_LISTING=$FF_LISTING" "FF_POOLLOG=$FF_POOL_LOG" "FF_LOCKFILE=$FF_LOCK"
    ff_env "FLEET_FILL_PREFLIGHT_CMD=bash $FF_STUBS/preflight.sh" "FLEET_FILL_ROUTE_CMD=bash $FF_STUBS/route.sh"
    ff_env "FLEET_FILL_WORKTREE_CMD=bash $FF_STUBS/worktree.sh" "FLEET_FILL_SLOTS_CMD=bash $FF_STUBS/slots.sh" "FLEET_FILL_THREADS_CMD=bash $FF_STUBS/threads.sh"
    ff_env "FLEET_FILL_HOLDS_CMD=bash $FF_STUBS/holds.sh" "FLEET_FILL_CHECKNAME_CMD=bash $FF_STUBS/checkname.sh"
    ff_env "FLEET_FILL_GEN_CMD=bash $FF_STUBS/record.sh" "FLEET_FILL_LAUNCHPRE_CMD=bash $FF_STUBS/record.sh" "FLEET_FILL_MANIFEST_CMD=bash $FF_STUBS/record.sh"
    ff_env "FILL_POOL_CMD=$FF_STUBS/pool.sh" "NEXT_DISPATCH_MIRROR=$FF_MIRROR" "FLEET_FILL_CLOCK_FILE=$FF_CLOCK" "HIMMEL_ROUTE_LEDGER=$WORK/route-ledger.jsonl"
    ff_env "JIRA_PROJECT_KEY=ACME" "FF_VERDICT=PROCEED"
    printf '0\n' > "$FF_CLOCK"
}

ff_run() {
    : > "$WORK/err"
    FF_OUT="$(env -i HOME="$FF_HOME" PATH="${FF_PATH:-$PATH}" HANDOVER_DIR="$FF_HO" USER_SLUG=tester TMPDIR="$WORK/scratch" "${FF_ENV[@]}" "${FF_BASH:-bash}" "$FF_FILL" "$@" 2>"$WORK/err")"
    FF_RC=$?
    FF_ERR="$(<"$WORK/err")"
}
ff_plan() { ff_run --doc "$FF_DOC" --workers-from "$FF_MAN" --plan-only "$@"; }
ff_picks() { printf '%s\n' "$FF_OUT" | grep -c '^PICK ' || true; }
ff_pick_keys() { printf '%s\n' "$FF_OUT" | sed -n 's/^PICK [0-9]* \(reserve=[^ ]* \)\{0,1\}track=[^ ]* w[^ ]* \([A-Z]*-[0-9]*\) .*/\2/p' | tr '\n' ' ' | sed 's/ $//'; }
ff_skip_of() { printf '%s\n' "$FF_OUT" | grep "^SKIP $1 " | head -n 1; }
ff_rows() { jq -r "$1" "$FF_LEDGER" 2>/dev/null | tr '\n' ' ' | sed 's/ $//'; }
ff_nrows() { local n; n="$(grep -c . "$FF_LEDGER" 2>/dev/null)"; printf '%s' "${n:-0}"; }  # swallow-ok: a missing ledger counts 0 rows
ff_set_fo() { { sed '$d' "$FF_LISTING"; printf '%s\n' "$1"; } > "$WORK/listing.tmp"; cat "$WORK/listing.tmp" > "$FF_LISTING"; }
ff_calls() { if [ -r "$FF_LOG" ]; then cat "$FF_LOG"; fi; } # read-sink-ok: a fixture path the suite itself created under its own scratch dir, never agent input
ff_reset_state() {
    local n
    : > "$FF_LEDGER"; : > "$FF_LOG"; rm -f "$FF_LOCK" "$FF_POOL_LOG"
    ff_manifests
    ff_doc
    ff_fleet 22
    ff_slots 5 6
    ff_route_default
    ff_pool_write $FF_KEYS
    for n in $FF_KEYS; do [ -e "$FF_MIRROR/ACME-$n.md" ] || ff_mirror_one "ACME-$n"; done
    printf '[]\n' > "$FF_B/focus-chains.json"
    printf '{"schema":1,"target":40}\n' > "$FF_B/fleet-control.json"
    ff_wire
}
