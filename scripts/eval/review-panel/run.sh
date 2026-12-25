#!/usr/bin/env bash
# scripts/eval/review-panel/run.sh - one review-panel recall sweep.
# Lints the fixture set, feeds each frozen diff to critic-panel.sh on stdin from
# an empty scratch dir outside any git checkout (the critic sees the diff and
# nothing else: never the key, never this repo), then scores the outputs with
# score.py and appends one eval-runs row.
#
# usage: run.sh --out <dir> [--fixtures <dir>] [--key <file>] [--tiers <t>]
#               [--critics a,b] [--only case-01,...] [--meta-json <json>]
#               [--ledger <path> | --no-ledger] [--model <m>] [--delta] [--allow-claude-api]
#   --allow-claude-api  the explicit opt-in to run a claude-api critic (billed per API token,
#              operator decision 525); without it a sweep whose roster holds one refuses before
#              the first case.
#   --delta    sweep only the delta cases (a subset sweep, like --only; exclusive with it).
#              A delta case (key "delta": true, files <id>.patch + <id>.delta.patch) is fed as
#              diff = the fix delta, with --context-file = the round-1 diff then the delta; any
#              sweep feeds delta cases that way, with or without --delta.
#   --tiers   CRITIC_PANEL_TIERS for the panel (default paid: the paid rows of the registry; a
#              claude-api row an overlay adds is billed per token, so that sweep refuses without --allow-claude-api).
#   --model    the critic model, recorded on the row and in its config.
#   --critics  the critics the sweep runs and reports (default: the registry rows in --tiers).
#              The registry is the swept tree's critics.json with critics.local.json merged over it
#              (scripts/lib/critics-config.sh); the panel roster is it cut to these slugs, so
#              "--critics codex" never calls a claude row and a slug the overlay drops never runs.
#
#   --src      the repo real cases' base and fix commits live in (default this checkout).
#
#        run.sh --paired <snapshot> [--head <rev>] [--repeats N] [--results <file>] --out <dir> [sweep flags]
#   One run, one pinned commit: sweeps <snapshot> (base) and <head> (default HEAD) concurrently, each in its
#   own scratch tree, N times each, and appends their rows (fields snapshot and side) to --results (default
#   results.jsonl) only when every sweep exported. Refused unless <snapshot> is an ancestor of <head> and both
#   carry the same fixtures and key; takes no --fixtures or --key. README: Paired snapshot sweeps.
#
#        run.sh --case-repo <case-id> --out <dest> [--src <repo>] [--fixtures <dir>] [--key <file>]
#   Builds the case's scratch repo, no panel call: the case's `base` tree from
#   <repo> (default this checkout) without scripts/eval/review-panel/, one commit,
#   then the case diff as a second commit. No later history, no CR ledger, no key (I9).
# Env: REVIEW_PANEL_CMD (default scripts/cr/critic-panel.sh; the test seam),
#      REVIEW_PANEL_SCRATCH (default a fresh mktemp -d), CRITIC_PARALLEL (default 1: the
#      panel runs a case's critics at once; 0 runs them one by one; the manifest records it).
# Exit: 0 scored; 2 usage, refused lint or bad dirs; 64 --subject refused (a named critic shares the subject's vendor, or no critic is vendor-disjoint); else score.py's exit.
# Draws codex bank per fixture: the chief runs it, never a test (README).
set -uo pipefail
export CRITIC_PARALLEL="${CRITIC_PARALLEL:-1}"

HERE="$(cd "$(dirname "$0")" && pwd)"
PANEL="${REVIEW_PANEL_CMD:-$HERE/../../cr/critic-panel.sh}"
fixtures="$HERE/fixtures"; key="$HERE/key/seeds.json"
out=""; tiers="paid"; critics=""; only=""; meta="{}"; ledger_args=(); model=""; case_repo=""; src=""; delta_only=0; allow_claude=0
paired=""; head_rev=""; repeats=1; results="$HERE/results.jsonl"; inputs_given=0; fwd=(); paired_flags=""
jobs_given=0; jobs=""; case_pids=""; ncase=0; admit_stop_file=""; pid_base=""; pid_head=""; _kill_tree_visited=""
path_pins=()
subjects=()

while [ $# -gt 0 ]; do
    case "$1" in
        --out|--subject|--fixtures|--key|--tiers|--critics|--only|--meta-json|--ledger|--model|--case-repo|--src|--paired|--head|--repeats|--results|--jobs|--path)
            if [ $# -lt 2 ]; then echo "run.sh: $1 needs a value" >&2; exit 2; fi ;;
    esac
    case "$1" in
        --case-repo) case_repo="${2:-}"; shift 2 ;;
        --src) src="${2:-}"; shift 2 ;;
        --subject) subjects+=("${2:-}"); fwd+=("$1" "${2:-}"); shift 2 ;;
        --out) out="${2:-}"; shift 2 ;;
        --fixtures) fixtures="${2:-}"; inputs_given=1; shift 2 ;;
        --key) key="${2:-}"; inputs_given=1; shift 2 ;;
        --tiers) tiers="${2:-}"; fwd+=("$1" "$tiers"); shift 2 ;;
        --critics) critics="${2:-}"; fwd+=("$1" "$critics"); shift 2 ;;
        --only) only="${2:-}"; fwd+=("$1" "$only"); shift 2 ;;
        --meta-json) meta="${2:-}"; fwd+=("$1" "$meta"); shift 2 ;;
        --ledger) ledger_args=(--ledger "${2:-}"); fwd+=("$1" "${2:-}"); shift 2 ;;
        --no-ledger) ledger_args=(--no-ledger); fwd+=("$1"); shift ;;
        --delta) delta_only=1; fwd+=("$1"); shift ;;
        --allow-claude-api) allow_claude=1; fwd+=("$1"); shift ;;
        --model) model="${2:-}"; fwd+=("$1" "$model"); shift 2 ;;
        --jobs) jobs_given=1; jobs="${2:-}"; fwd+=("$1" "$jobs"); shift 2 ;;
        --paired) paired="${2:-}"; shift 2 ;;
        --path) path_pins+=("${2:-}"); shift 2 ;;
        --head) head_rev="${2:-}"; paired_flags="$paired_flags $1"; shift 2 ;;
        --repeats) repeats="${2:-}"; paired_flags="$paired_flags $1"; shift 2 ;;
        --results) results="${2:-}"; paired_flags="$paired_flags $1"; shift 2 ;;
        *) echo "run.sh: unknown argument: $1" >&2; exit 2 ;;
    esac
done
[ -n "$out" ] || { echo "run.sh: --out <dir> is required" >&2; exit 2; }
if [ "$jobs_given" = 1 ]; then
    case "$jobs" in
        1|2|3|4) ;;
        *) echo "run.sh: --jobs needs an integer from 1 to 4 - no panel call made" >&2; exit 2 ;;
    esac
    backoff="${REVIEW_PANEL_ADMIT_BACKOFF_SECS:-30}"
    case "$backoff" in
        ''|*[!0-9]*) backoff=-1 ;;
        *) if [ "${#backoff}" -le 3 ]; then backoff=$((10#$backoff)); else backoff=-1; fi ;;
    esac
    if [ "$backoff" -lt 0 ] || [ "$backoff" -gt 300 ]; then
        echo "run.sh: REVIEW_PANEL_ADMIT_BACKOFF_SECS needs an integer from 0 to 300 - no panel call made" >&2
        exit 2
    fi
fi
if [ -z "$paired" ] && [ -n "$paired_flags" ]; then
    echo "run.sh:$paired_flags need --paired: without it this would be an unpaired paid sweep - no panel call made" >&2
    exit 2
fi
if [ -n "$paired" ] && [ "${#path_pins[@]}" -gt 0 ]; then
    echo "run.sh: --path pins the launch path of one sweep and --paired runs two trees: drop one - no panel call made" >&2
    exit 2
fi

if [ -n "$case_repo" ]; then
    src="${src:-$(git -C "$HERE" rev-parse --show-toplevel)}" || exit 2
    patch="$fixtures/$case_repo.patch"
    [ -f "$patch" ] || { echo "run.sh: no fixture $patch" >&2; exit 2; }
    base="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["cases"].get(sys.argv[2], {}).get("base") or "")' \
        "$key" "$case_repo")" || exit 2
    [ -n "$base" ] || { echo "run.sh: $case_repo has no base in $key" >&2; exit 2; }
    [ ! -e "$out" ] || { echo "run.sh: $out exists - refusing to build a case repo into it" >&2; exit 2; }
    patch="$(cd "$(dirname "$patch")" && pwd)/$(basename "$patch")"
    git init -q "$out" || exit 2
    gc=(git -C "$out" -c user.name=review-panel -c user.email=review-panel@example.invalid
        -c core.hooksPath=/dev/null -c commit.gpgsign=false)
    git -C "$src" archive "$base" -- . ':(exclude)scripts/eval/review-panel' | tar -x -C "$out" \
        || { echo "run.sh: cannot export $base from $src" >&2; exit 2; }
    sed -nE 's#^diff --git a/([^ ]+) b/.*#\1#p' "$patch" | while IFS= read -r touched; do
        [ -f "$out/$touched" ] && perl -pi -e 's/(?<![A-Z0-9])(?:HIMMEL|LUNA|SALUS)-(\d+)/ACME-$1/g; s/(?<![A-Za-z0-9])himmel-(\d+)/acme-$1/g; s/(?<![A-Za-z0-9])Himmel-(\d+)/Acme-$1/g' "$out/$touched"
    done
    "${gc[@]}" add -A && "${gc[@]}" commit -q -m "base $base" || exit 2
    "${gc[@]}" apply --index "$patch" || { echo "run.sh: $case_repo does not apply to $base" >&2; exit 2; }
    "${gc[@]}" commit -q -m "$case_repo" || exit 2
    exit 0
fi

[ "${HIMMEL_BILLED_OK:-}" = 1 ] || { echo "run.sh: draws codex bank per fixture; set HIMMEL_BILLED_OK=1 (on-demand only)" >&2; exit 2; }

freeze_tree() {
    local pass=0 snap set="" grew new p cpid ppid
    frozen_pids=""
    set=" $1"
    while [ "$pass" -lt 8 ]; do
        snap="$(ps -eo pid=,ppid= 2>/dev/null)"
        grew=1
        while [ "$grew" = 1 ]; do
            grew=0
            while read -r cpid ppid; do
                case " $set " in
                    *" $cpid "*) ;;
                    *" $ppid "*) set="$set $cpid"; grew=1 ;;
                esac
            done <<< "$snap"
        done
        new=0
        for p in $set; do
            case " $frozen_pids " in *" $p "*) continue ;; esac
            if kill -STOP "$p" 2>/dev/null; then frozen_pids="$frozen_pids $p"; new=1; fi
        done
        [ "$new" = 1 ] || break
        pass=$((pass + 1))
    done
}

stop_cases() {
    local p live="" list="" i alive
    for p in "$@"; do
        if kill -0 "$p" 2>/dev/null; then live="$live $p"; fi
    done
    [ -n "$live" ] || return 0
    [ -z "$admit_stop_file" ] || : > "$admit_stop_file"
    . "$HERE/../../lib/kill-tree.sh" || { echo "run.sh: cannot load scripts/lib/kill-tree.sh" >&2; return 0; }
    freeze_tree "$live"
    for p in $live; do
        KILL_TREE_SWEEPS=1 kill_tree "$p"
        list="$list $_kill_tree_visited"
    done
    for p in $live; do kill_tree "$p"; done
    for p in $frozen_pids; do kill -TERM "$p" 2>/dev/null; done
    for p in $frozen_pids; do kill -CONT "$p" 2>/dev/null; done
    list="$list $frozen_pids"
    i=0
    while [ "$i" -lt 100 ]; do
        alive=0
        for p in $list; do kill -0 "$p" 2>/dev/null && alive=1; done
        [ "$alive" = 1 ] || break
        sleep 0.1
        i=$((i + 1))
    done
    for p in $list; do kill -0 "$p" 2>/dev/null && kill -KILL "$p" 2>/dev/null; done
    return 0
}

if [ -n "$paired" ]; then
    if [ "$jobs_given" = 1 ]; then
        pair_stop() {
            stop_cases ${pid_base:+"$pid_base"} ${pid_head:+"$pid_head"}
            wait ${pid_base:+"$pid_base"} ${pid_head:+"$pid_head"}
            exit "$1"
        }
        trap 'pair_stop 130' INT
        trap 'pair_stop 143' TERM
    fi
    [ "$inputs_given" = 0 ] || { echo "run.sh: --paired reads each side's own fixtures and key: drop --fixtures and --key" >&2; exit 2; }
    case "$repeats" in ''|*[!0-9]*) repeats=0 ;; *) repeats=$((10#$repeats)) ;; esac
    [ "$repeats" -ge 1 ] || { echo "run.sh: --repeats needs a positive integer" >&2; exit 2; }
    top="$(git -C "$HERE" rev-parse --show-toplevel)" || exit 2
    rel="$(git -C "$HERE" rev-parse --show-prefix)" || exit 2
    snap="$(git -C "$top" rev-parse --verify "$paired^{commit}" 2>/dev/null)" \
        || { echo "run.sh: --paired $paired is not a commit - no panel call made" >&2; exit 2; }
    head_sha="$(git -C "$top" rev-parse --verify "${head_rev:-HEAD}^{commit}" 2>/dev/null)" \
        || { echo "run.sh: --head ${head_rev:-HEAD} is not a commit - no panel call made" >&2; exit 2; }
    git -C "$top" merge-base --is-ancestor "$snap" "$head_sha" \
        || { echo "run.sh: snapshot $snap is not an ancestor of head $head_sha - no panel call made" >&2; exit 2; }
    git -C "$top" diff --quiet "$snap" "$head_sha" -- "${rel}fixtures" "${rel}key" \
        || { echo "run.sh: the case set (fixtures, key) differs between snapshot and head: a paired sweep measures both sides on one case set - no panel call made" >&2; exit 2; }
    mkdir -p "$out" || exit 2
    out="$(cd "$out" && pwd)"
    pscratch="${REVIEW_PANEL_SCRATCH:-}"
    if [ -z "$pscratch" ]; then
        # shellcheck source=../../lib/prim.sh
        . "$HERE/../../lib/prim.sh" || { echo "run.sh: cannot load scripts/lib/prim.sh" >&2; exit 2; }
        pscratch="$(tmpdir)" || exit 2
    fi
    prun="$pscratch/paired-$$"
    # shellcheck source=../../lib/worktree-prune-scoped.sh
    . "$HERE/../../lib/worktree-prune-scoped.sh" || { echo "run.sh: cannot load scripts/lib/worktree-prune-scoped.sh" >&2; exit 2; }
    mkdir -p "$prun/trees" || exit 2
    trap 'git -C "$top" worktree remove --force "$prun/trees/base" >/dev/null 2>&1; git -C "$top" worktree remove --force "$prun/trees/head" >/dev/null 2>&1; worktree_prune_under "$top" "$prun/trees"' EXIT
    git -C "$top" worktree add -q --detach "$prun/trees/base" "$snap" || exit 2
    git -C "$top" worktree add -q --detach "$prun/trees/head" "$head_sha" || exit 2
    if [ "$jobs_given" = 1 ]; then
        for side in base head; do
            probe_err="$(bash "$prun/trees/$side/${rel}run.sh" --jobs 1 2>&1 >/dev/null)"; probe_rc=$?
            if [ "$probe_rc" != 2 ] || ! grep -qxF 'run.sh: --out <dir> is required' <<< "$probe_err"; then
                probe_sha="$snap"; [ "$side" = head ] && probe_sha="$head_sha"
                echo "run.sh: --jobs needs a runner that knows it on both sides; the $side tree at $probe_sha predates it - no panel call made" >&2
                exit 2
            fi
        done
    fi
    sweep_side() {
        local side="$1" n="$2" tree="$prun/trees/$1" o="$out/$1-$2"
        rm -f "$o.row.jsonl" || return 2
        REVIEW_PANEL_SCRATCH="$prun/work/$side-$n" PYTHONDONTWRITEBYTECODE=1 \
            bash "$tree/${rel}run.sh" --out "$o" ${fwd[@]+"${fwd[@]}"} || return $?
        python3 "$HERE/score.py" export-row "$o" --repo "$tree" --snapshot "$snap" --side "$side" --results "$o.row.jsonl"
    }
    rc=0; n=1
    while [ "$n" -le "$repeats" ] && [ "$rc" = 0 ]; do
        sig_pending=""
        if [ "$jobs_given" = 1 ]; then
            trap 'sig_pending=130' INT
            trap 'sig_pending=143' TERM
        fi
        sweep_side base "$n" & pid_base=$!
        [ -z "$sig_pending" ] || pair_stop "$sig_pending"
        sweep_side head "$n" & pid_head=$!
        if [ "$jobs_given" = 1 ]; then
            trap 'pair_stop 130' INT
            trap 'pair_stop 143' TERM
            [ -z "$sig_pending" ] || pair_stop "$sig_pending"
        fi
        wait "$pid_base" || rc=$?
        wait "$pid_head" || rc=$?
        pid_base=""; pid_head=""
        n=$((n + 1))
    done
    [ "$rc" = 0 ] || { echo "run.sh: a paired sweep failed (exit $rc): no row written" >&2; exit "$rc"; }
    n=1
    while [ "$n" -le "$repeats" ]; do
        cat "$out/base-$n.row.jsonl" "$out/head-$n.row.jsonl" >> "$results" || exit 2
        n=$((n + 1))
    done
    echo "run.sh: paired sweep of snapshot $snap: base $snap and head $head_sha x$repeats -> $results"
    exit 0
fi

if [ ! -d "$fixtures" ] || [ ! -f "$key" ]; then
    echo "run.sh: no fixtures dir or key" >&2
    exit 2
fi

if ! python3 "$HERE/score.py" lint --fixtures "$fixtures" --key "$key" ${src:+--src "$src"}; then
    echo "run.sh: fixture lint failed - no panel call made" >&2
    exit 2
fi

registry="$(mktemp -t review-panel-registry.XXXXXX)" || exit 2
if [ "$jobs_given" = 1 ]; then
    trap 'stop_cases $case_pids; rm -f "$registry"' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
else
    trap 'rm -f "$registry"' EXIT
fi
# shellcheck source=../../lib/critics-config.sh
base_json="${CRITICS_BASE_JSON:-$HERE/../../cr/critics.json}"
if ! { . "$HERE/../../lib/critics-config.sh" &&
       CRITICS_BASE_JSON="$base_json" critics_config_resolve "$HERE/../../cr" > "$registry"; }; then
    echo "run.sh: the critics registry does not resolve - no panel call made" >&2
    exit 2
fi

critics_given=0
[ -z "$critics" ] || critics_given=1
if [ -z "$critics" ]; then
    critics="$(python3 -c 'import json,sys
tiers=set(sys.argv[2].split(","))
print(",".join(r["slug"] for r in json.load(open(sys.argv[1]))["panel"] if r.get("tier") in tiers))' \
        "$registry" "$tiers")" || critics=""
fi

deltas="$(python3 -c 'import json,sys
print(",".join(sorted(c for c, v in json.load(open(sys.argv[1]))["cases"].items() if v.get("delta") is True)))' "$key")" || exit 2
if [ "$delta_only" = 1 ]; then
    [ -z "$only" ] || { echo "run.sh: --delta and --only are exclusive - no panel call made" >&2; exit 2; }
    [ -n "$deltas" ] || { echo "run.sh: --delta but the key marks no delta case - no panel call made" >&2; exit 2; }
    only="$deltas"
fi

if [ -n "$only" ] && ! python3 -c 'import json,sys
cases=json.load(open(sys.argv[1]))["cases"]
bad=sorted({c for c in sys.argv[2].split(",") if c} - set(cases))
if bad: sys.exit("run.sh: --only names cases the key lacks: %s - no panel call made" % ",".join(bad))' "$key" "$only"; then
    exit 2
fi
if [ -z "$critics" ]; then
    echo "run.sh: no critic roster (--critics, or critics.json rows in --tiers) - no panel call made" >&2
    exit 2
fi

if [ "${#subjects[@]}" -gt 0 ]; then
    # shellcheck source=../lib/disjoint-graders.sh
    . "$HERE/../lib/disjoint-graders.sh" || { echo "run.sh: cannot load scripts/eval/lib/disjoint-graders.sh" >&2; exit 2; }
    kept=""
    for slug in $(printf '%s' "$critics" | tr ',' ' '); do
        cid="$(python3 -c 'import json,sys
rows = {r["slug"]: r for r in json.load(open(sys.argv[1]))["panel"]}
r = rows.get(sys.argv[2], {})
print(r.get("model") or sys.argv[2])' "$registry" "$slug")" || exit 2
        if dg_refuse "critic" "$cid" "${subjects[@]}" 2>/dev/null; then
            kept="${kept:+$kept,}$slug"
        elif [ "$critics_given" = 1 ]; then
            echo "run.sh: critic '$slug' is the same vendor as the subject (${subjects[*]}) - no panel call made" >&2
            exit 64
        else
            echo "run.sh: dropping critic '$slug': same vendor as the subject (${subjects[*]})" >&2
        fi
    done
    if [ -z "$kept" ]; then
        echo "run.sh: no critic is vendor-disjoint from the subject (${subjects[*]}) - no panel call made" >&2
        exit 64
    fi
    critics="$kept"
fi

mkdir -p "$out" || exit 2
out="$(cd "$out" && pwd)"
admit_stop_file="$out/.admit-stop"
scratch="${REVIEW_PANEL_SCRATCH:-}"
if [ -z "$scratch" ]; then
    # shellcheck source=../../lib/prim.sh
    . "$HERE/../../lib/prim.sh" || { echo "run.sh: cannot load scripts/lib/prim.sh" >&2; exit 2; }
    scratch="$(tmpdir)" || exit 2
fi
mkdir -p "$scratch" || exit 2
if git -C "$scratch" rev-parse --git-dir >/dev/null 2>&1; then
    echo "run.sh: scratch $scratch is inside a git checkout - refusing" >&2
    exit 2
fi

roster="$out/critics.run.json"
python3 -c 'import json,sys
src,dst,critics,tiers,allow,base=sys.argv[1:7]
reg=json.load(open(src)); keep=set(critics.split(","))
base=json.load(open(base)); floor=base.get("claude_floor")
local=(reg.get("files") or {}).get("local")
if local:
    over=json.load(open(local))
    if isinstance(over, dict) and "claude_floor" in over: floor=over["claude_floor"]
slug=(floor.get("slug") or "claude") if isinstance(floor, dict) else None
if slug in keep and floor.get("model") and not any(r.get("slug") == slug for r in reg["panel"] + base.get("panel", [])):
    row={"slug": slug, "model": floor["model"], "provider": "claude-api", "route_provider": "claude-api",
         "tier": "paid", "mode": "advisory"}
    row.update({k: floor[k] for k in ("effort", "perspective") if floor.get(k)})
    reg["panel"].append(row)
reg["panel"]=[r for r in reg["panel"] if r["slug"] in keep]
claude_like=lambda p: str(p or "").startswith("claude") or p in ("api", "subscription")
bill=[r["slug"] for r in reg["panel"] if r.get("tier") in set(tiers.split(",")) and (claude_like(r.get("provider")) or claude_like(r.get("route_provider")))]
if bill and allow != "1":
    sys.exit("run.sh: the roster holds a billed claude-api critic (%s) - pass --allow-claude-api or drop it from --critics - no panel call made" % ",".join(bill))
json.dump(reg, open(dst, "w"))' "$registry" "$roster" "$critics" "$tiers" "$allow_claude" "$base_json" || exit 2

requests="$(python3 -c 'import json,os,subprocess,sys
roster,launcher=sys.argv[1:3]
def stop(why): sys.exit("run.sh: %s - no panel call made" % why)
rows=json.load(open(roster))["panel"]; pins={}
for pin in sys.argv[3:]:
    slug,sep,name=pin.partition("=")
    if not (sep and slug and name): stop("--path needs <slug>=<name>, got %s" % pin)
    if slug not in [r["slug"] for r in rows]: stop("--path names critic %s, which the run roster does not hold" % slug)
    if slug in pins: stop("--path names critic %s twice" % slug)
    pins[slug]=name
if not os.path.isfile(launcher): stop("no launcher beside the panel: %s" % launcher)
text=lambda v: isinstance(v, str) and v != ""
asked={}
for r in rows:
    slug=r["slug"]; handed=str(r.get("route_provider") or "")
    p=subprocess.run(["bash", launcher, "--print-launch", "--model", str(r.get("model") or ""), "--provider", handed, "--slug", slug],
                     stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, env=dict(os.environ, CRITICS_JSON=roster))
    if p.returncode != 0: stop("the launcher would not launch critic %s (exit %d)" % (slug, p.returncode))
    try: a=json.loads(p.stdout)
    except ValueError: a=None
    if not (isinstance(a, dict) and text(a.get("path")) and text(a.get("provider")) and "profile" in a and "effort" in a
            and (a["profile"] is None or text(a["profile"])) and (a["effort"] is None or isinstance(a["effort"], str))):
        stop("the launcher gave no launch answer for critic %s (path, provider, profile, effort)" % slug)
    if not r.get("effort"): stop("critic %s has no effort on its roster row" % slug)
    if a["effort"] != r["effort"]:
        stop("critic %s: the roster asks effort %s and the launcher would run %s" % (slug, r["effort"], a["effort"]))
    if "profile_passed" in a and a["profile_passed"] != a["profile"]:
        stop("critic %s: the launcher asks hermes profile %s and the launch would pass %s (is the profile under the hermes home?)" % (slug, a["profile"], a["profile_passed"]))
    if slug in pins and pins[slug] != a["path"]:
        stop("critic %s: --path asks %s and the launcher would take %s" % (slug, pins[slug], a["path"]))
    asked[slug]={"handed_provider": handed, "provider": a["provider"], "path": pins.get(slug)}
print(json.dumps(asked, sort_keys=True))' "$roster" "$(dirname "$PANEL")/critic-first-pass.sh" ${path_pins[@]+"${path_pins[@]}"})" || exit 2

if [ "$jobs_given" = 1 ]; then
    export REVIEW_PANEL_JOBS="$jobs" REVIEW_PANEL_ADMIT_BACKOFF_SECS="$backoff"
else
    unset REVIEW_PANEL_JOBS REVIEW_PANEL_ADMIT_BACKOFF_SECS
fi
python3 "$HERE/score.py" stamp "$out" --fixtures "$fixtures" --key "$key" --panel "$PANEL" --tiers "$tiers" --only "$only" \
    --critics "$critics" --requests "$requests" ${model:+--model "$model"} || exit 2
if [ "$jobs_given" = 1 ]; then
    rm -rf "$out/admission-reruns.log" "$out/.admit-final-streak" "$out/.admit-breaker" "$out/.admit-stop" "$out/.admit-lock" || exit 2
else
    rm -f "$out/admission-reruns.log" || exit 2
fi

panel_call() {
    mkdir -p "$out/$1.launches/$3" || exit 2
    (cd "$2" && env -u CR_PROFILE -u CRITIC_FIRST_PASS -u CRITIC_INVOKE -u CRITIC_LAUNCH_RECEIPTS CRITIC_PANEL_TIERS="$tiers" \
        CR_TRIVIALITY_OVERRIDE=full CRITIC_KNOWN_FINDINGS=0 CRITICS_JSON="$roster" CRITIC_LAUNCH_RECEIPTS="$out/$1.launches/$3" \
        bash "$PANEL" ${ctx_args[@]+"${ctx_args[@]}"} < diff.patch > "$out/$1.md" 2> "$out/$1.err")
    echo "$?" > "$out/$1.rc"
}

admit_lock() {
    local i=0
    while ! mkdir "$out/.admit-lock" 2>/dev/null; do  # prim-ok: the run's own bounded mkdir lock on its out dir, named in the README
        i=$((i + 1))
        [ "$i" -le 50 ] || return 1
        sleep 0.1
    done
}

admit_unlock() { rmdir "$out/.admit-lock" 2>/dev/null || true; }

admit_log() { printf '%s\n' "$1" >> "$out/admission-reruns.log"; }

run_case() {
    local cid="$1" dir="$2" attempt=1 slug streak
    if [ "$jobs_given" != 1 ]; then
        panel_call "$cid" "$dir" 1
        return 0
    fi
    while [ ! -e "$out/.admit-stop" ]; do
        panel_call "$cid" "$dir" "$attempt"
        [ ! -e "$out/.admit-stop" ] || return 0
        if ! slug="$(python3 "$HERE/score.py" cap-refused "$out/$cid.err" 2>/dev/null)"; then
            if [ -s "$out/.admit-final-streak" ] && admit_lock; then
                : > "$out/.admit-final-streak"
                admit_unlock
            fi
            return 0
        fi
        if ! admit_lock; then
            admit_log "$cid lock busy, no re-run"
            return 0
        fi
        if [ "$attempt" -ge 3 ]; then
            admit_log "$(date -u +%Y-%m-%dT%H:%M:%SZ) $cid attempt 3 refused-at-cap $slug final"
            if [ ! -e "$out/.admit-breaker" ]; then
                streak="$(cat "$out/.admit-final-streak" 2>/dev/null)"
                streak=$((${streak:-0} + 1))
                echo "$streak" > "$out/.admit-final-streak"
                if [ "$streak" -ge 3 ]; then
                    : > "$out/.admit-breaker"
                    admit_log "$cid breaker: 3 cases in a row final, no more re-runs"
                fi
            fi
            admit_unlock
            return 0
        fi
        if [ -e "$out/.admit-breaker" ]; then
            admit_unlock
            return 0
        fi
        admit_log "$(date -u +%Y-%m-%dT%H:%M:%SZ) $cid attempt $attempt refused-at-cap $slug"
        admit_unlock
        sleep $((attempt * backoff))
        attempt=$((attempt + 1))
    done
}

reap_cases() {
    local p live=""
    ncase=0
    for p in $case_pids; do
        if kill -0 "$p" 2>/dev/null; then live="$live $p"; ncase=$((ncase + 1)); else wait "$p" || true; fi
    done
    case_pids="$live"
}

for patch in "$fixtures"/case-*.patch "$fixtures"/real-*.patch "$fixtures"/delta-*.patch; do
    [ -e "$patch" ] || continue
    case "$patch" in *.delta.patch) continue ;; esac
    cid="$(basename "$patch" .patch)"
    if [ -n "$only" ]; then
        case ",$only," in *",$cid,"*) ;; *) continue ;; esac
    fi
    dir="$scratch/$cid"
    rm -rf "$dir" && mkdir -p "$dir" || exit 2
    ctx_args=()
    case ",$deltas," in
        *",$cid,"*)
            cp "$fixtures/$cid.delta.patch" "$dir/diff.patch" || exit 2
            cat "$patch" "$fixtures/$cid.delta.patch" > "$dir/context.patch" || exit 2
            ctx_args=(--context-file context.patch) ;;
        *) cp "$patch" "$dir/diff.patch" || exit 2 ;;
    esac
    echo "run.sh: $cid" >&2
    if [ "$jobs_given" = 1 ]; then
        reap_cases
        while [ "$ncase" -ge "$jobs" ]; do sleep 1; reap_cases; done
        sig_pending=""
        trap 'sig_pending=130' INT
        trap 'sig_pending=143' TERM
        run_case "$cid" "$dir" &
        case_pids="$case_pids $!"
        ncase=$((ncase + 1))
        trap 'exit 130' INT
        trap 'exit 143' TERM
        [ -z "$sig_pending" ] || exit "$sig_pending"
    else
        run_case "$cid" "$dir"
    fi
done
for pid in $case_pids; do wait "$pid" || true; done
case_pids=""

python3 "$HERE/score.py" stamp "$out" --recheck --fixtures "$fixtures" --key "$key" --panel "$PANEL" --tiers "$tiers" --only "$only" || exit 2

python3 "$HERE/score.py" score --outputs "$out" --fixtures "$fixtures" --key "$key" \
    --critics "$critics" ${only:+--only "$only"} ${model:+--model "$model"} --meta-json "$meta" \
    --json "$out/scores.json" ${ledger_args[@]+"${ledger_args[@]}"}
