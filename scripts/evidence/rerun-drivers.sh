#!/usr/bin/env bash
# rerun-drivers.sh - bounded batch re-verification of merged proof drivers against the current HEAD.
#   rerun-drivers.sh [--dir <path>] [--driver <path>] [--limit <N>] [--timeout <sec>] [--report <file>] [--report-only] [--shard <i>/<n>]
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES

SELF="${BASH_SOURCE[0]}"
case "$SELF" in /*) ;; *) SELF="$PWD/$SELF" ;; esac
HERE="${SELF%/*}"
have_git=1
ROOT="$(git -C "$HERE" rev-parse --show-toplevel 2>/dev/null)" || { have_git=0; ROOT="${HERE%/scripts/evidence}"; }
[ -d "$ROOT/scripts/evidence" ] || { echo "rerun-drivers: cannot find the checkout" >&2; exit 2; }

usage() { echo "usage: rerun-drivers.sh [--dir <path>] [--driver <path>] [--limit <N>] [--timeout <sec>] [--report <file>] [--report-only] [--shard <i>/<n>]" >&2; exit 2; }

dir="$ROOT/scripts/evidence/drivers/himmel" one="" limit=0 tmo=120 report="" report_only=0 shard=""
while [ $# -gt 0 ]; do
    case "$1" in
        --dir) [ $# -ge 2 ] || usage; dir="$2"; shift 2 ;;
        --driver) [ $# -ge 2 ] || usage; one="$2"; shift 2 ;;
        --limit) [ $# -ge 2 ] || usage; limit="$2"; shift 2 ;;
        --timeout) [ $# -ge 2 ] || usage; tmo="$2"; shift 2 ;;
        --report) [ $# -ge 2 ] || usage; report="$2"; shift 2 ;;
        --report-only) report_only=1; shift ;;
        --shard) [ -n "${2:-}" ] || usage; shard="$2"; shift 2 ;;
        *) usage ;;
    esac
done
case "$limit" in ''|*[!0-9]*) usage ;; esac
case "$tmo" in ''|*[!0-9]*) usage ;; esac
limit=$((10#$limit)) tmo=$((10#$tmo))
[ "$tmo" -gt 0 ] || usage
of=1
if [ -n "$shard" ]; then
    [[ $shard =~ ^([1-9][0-9]?)/([1-9][0-9]?)$ ]] || usage
    shard=${BASH_REMATCH[1]} of=${BASH_REMATCH[2]}
    [ "$shard" -le "$of" ] || usage
fi

if [ -n "$one" ]; then
    [ -f "$one" ] || { echo "rerun-drivers: no such driver: $one" >&2; exit 2; }
    drivers=("$one")
else
    [ -d "$dir" ] || { echo "rerun-drivers: no such driver dir: $dir" >&2; exit 2; }
    drivers=()
    while IFS= read -r f; do drivers+=("$f"); done < <(find "$dir/" -maxdepth 1 -type f -name '*.sh' | LC_ALL=C sort)  # gnu-ok: BSD find supports -maxdepth
fi
[ "${#drivers[@]}" -gt 0 ] || { echo "rerun-drivers: no drivers found" >&2; exit 2; }
[ "$limit" -eq 0 ] || [ "${#drivers[@]}" -le "$limit" ] || drivers=("${drivers[@]:0:$limit}")
if [ -n "$shard" ]; then
    part=()
    for i in "${!drivers[@]}"; do
        [ $((i % of)) -ne $((shard - 1)) ] || part+=("${drivers[$i]}")
    done
    [ "${#part[@]}" -gt 0 ] || { echo "rerun-drivers: no drivers in this part" >&2; exit 2; }
    drivers=("${part[@]}")
fi

scratch="$(mktemp -d "${TMPDIR:-${HOME:-.}}/rerun-drivers.XXXXXX")" || { echo "rerun-drivers: no scratch dir" >&2; exit 2; } # prim-ok: operator CLI, no shared lib
scratch="$(cd "$scratch" && pwd -P)"
trap 'rm -rf "$scratch"' EXIT
clone="$scratch/repo"
head_sha=""
if [ "$have_git" -eq 1 ]; then
    head_sha="$(git -C "$ROOT" rev-parse HEAD)" || exit 2
    if ! git clone -q --local --no-hardlinks --no-checkout "$ROOT" "$clone" 2>/dev/null || ! git -C "$clone" checkout -q --detach "$head_sha" 2>/dev/null; then
        echo "rerun-drivers: cannot clone HEAD" >&2
        exit 2
    fi
else
    cp -R "$ROOT" "$clone" 2>/dev/null || { echo "rerun-drivers: cannot copy the checkout" >&2; exit 2; }
fi

target_ok() {
    local path="${1%%:*}" line body
    [[ $path =~ ^[A-Za-z0-9_./-]+$ && $path != /* && /$path/ != */../* ]] || return 1
    [ -f "$clone/$path" ] && [ ! -L "$clone/$path" ] || return 1
    case "$(cd "$(dirname "$clone/$path")" && pwd -P)/" in "$clone"/*) ;; *) return 1 ;; esac
    line="$(MUT_VALUE="$1" awk -f "$HERE/mutate-resolve.awk" "$clone/$path" 2>/dev/null)" || return 1
    body="$(sed -n "${line}p" "$clone/$path")"
    body="${body//[[:space:]]/}"
    case "$path" in *.sh|*.py) body="${body%%#*}" ;; esac
    case "$body" in ''|fi|done|'esac'|then|else|do|'{'|'}'|'('|')'|';;') return 1 ;; esac
    return 0
}

n=0 c_holds=0 c_broken=0 c_timeout=0 c_obsolete=0 c_skipped=0
rows=""
emit() { rows="$rows$1	$2	$3
"; }
for drv in "${drivers[@]}"; do
    n=$((n + 1))
    name="$drv"
    case "$drv" in "$ROOT"/*) name="${drv#"$ROOT"/}" ;; esac
    if [ ! -r "$drv" ]; then
        emit "$name" broken "unreadable driver"; c_broken=$((c_broken + 1)); continue
    fi
    drv_abs="$(cd "$(dirname "$drv")" && pwd -P)/$(basename "$drv")"
    case "$drv_abs" in "$ROOT"/*) [ ! -f "$clone/${drv_abs#"$ROOT"/}" ] || drv_abs="$clone/${drv_abs#"$ROOT"/}" ;; esac
    if ! grep -q '^# evidence:' "$drv_abs" 2>/dev/null; then
        emit "$name" skipped "no # evidence: header"; c_skipped=$((c_skipped + 1)); continue
    fi
    targets="$(sed -n 's/^# mutate:[[:space:]]*//p' "$drv_abs" | tr -d '\r')" || exit 2
    if [ -n "$targets" ] && [ ! -r "$HERE/mutate-resolve.awk" ]; then echo "rerun-drivers: cannot open $HERE/mutate-resolve.awk" >&2; exit 2; fi
    while IFS= read -r target; do
        if [ -n "$target" ] && ! target_ok "$target"; then
            emit "$name" obsolete-target "$target"; c_obsolete=$((c_obsolete + 1)); continue 2
        fi
    done <<< "$targets"
    wd="$scratch/run.$n"
    mkdir -p "$wd/tmp" "$wd/home"
    out="$wd/out"
    plain=0
    if [ "$have_git" -eq 1 ] && grep -qF '! -e .git ]] || exit 2' "$drv_abs"; then
        mv "$clone/.git" "$scratch/git" || { echo "rerun-drivers: cannot set .git aside" >&2; exit 2; }
        plain=1
    fi
    (cd "$clone" && exec > "$out" 2>&1 < /dev/null && env -u EVIDENCE_SIDE -u HIMMEL_LUNA_CONFIG_PATH -u HIMMEL_LANE_POLICY_PATH TMPDIR="$wd/tmp" HOME="$wd/home" HIMMEL_POLICY_FOLLOWS_HOME=1 EVIDENCE_REPO="$clone" \
        GIT_CONFIG_GLOBAL="$wd/home/.gitconfig" GIT_AUTHOR_NAME=rerun GIT_AUTHOR_EMAIL=rerun@invalid GIT_COMMITTER_NAME=rerun GIT_COMMITTER_EMAIL=rerun@invalid \
        bash "$HERE/../lib/look-timeout.sh" --name "$name" --log "$out" --report "$wd/look" --limit "$tmo" --most $((tmo * 5)) --grace 5 -- bash "$drv_abs")
    rc=$?
    cat "$wd/look" >&2
    if [ "$plain" -eq 1 ]; then
        { rm -rf "$clone/.git" && mv "$scratch/git" "$clone/.git"; } || { echo "rerun-drivers: cannot put .git back" >&2; exit 2; }
    fi
    if [ "$have_git" -eq 1 ]; then
        git -C "$clone" checkout -q -f --detach "$head_sha" 2>/dev/null
        git -C "$clone" clean -fdxq 2>/dev/null
    fi
    if [ "$rc" -eq 124 ] && grep -q ', stopping it\. Its processes:$' "$wd/look"; then
        emit "$name" timeout "exceeded ${tmo}s"; c_timeout=$((c_timeout + 1))
    elif [ "$rc" -eq 0 ] && grep -q '^EVIDENCE-CLAIM holds' "$out"; then
        emit "$name" holds "rc 0"; c_holds=$((c_holds + 1))
    else
        detail="$(grep -m1 '^EVIDENCE-CLAIM' "$out" | cut -c1-160)"
        emit "$name" broken "rc $rc ${detail:-no claim line}"; c_broken=$((c_broken + 1))
        { echo "--- $name, the end of its output:"; tail -n 20 "$out"; } >&2
    fi
done

printf '%s' "$rows"
[ -z "$report" ] || printf '%s' "$rows" > "$report" || { echo "rerun-drivers: cannot write report: $report" >&2; exit 2; }
echo "RERUN-SUMMARY drivers=$n holds=$c_holds broken=$c_broken timeout=$c_timeout obsolete-target=$c_obsolete skipped=$c_skipped"
[ "$report_only" -eq 1 ] && exit 0
[ $((c_broken + c_timeout + c_obsolete)) -eq 0 ]
