#!/usr/bin/env bash
# record.sh - records one side of a PR evidence pair from one committed driver (D2).
#   record.sh --mode pr|proof --ticket <KEY> --side before|after --ref <sha> --driver-ref <sha> --pr <N> --slug <owner/name> --out <dir> [--no-media] [--no-sandbox] [--test-gh <dir>] [--pin-ref <ref>] [--main-commit <sha>]
#   --pr-data <file> (mode pr): the saved `gh pr view` answer, for a rented test machine that has no GitHub access.
# shellcheck disable=SC2015
set -uo pipefail

DRIVERS=scripts/evidence/drivers

mode=""
refuse() {
    local rc="${2:-2}"
    [ "$mode" != verify ] || [ "${1%% *}" = claim-mismatch ] || rc=2
    printf 'EVIDENCE-REFUSED %s\n' "$1" >&2
    exit "$rc"
}
usage() {
    if [ "$mode" = verify ]; then
        printf 'usage: record.sh --mode verify --ticket <KEY> --side before|after|mutant --ref <sha> --driver-ref <sha> --expect holds|fails --out <dir> [--base <sha> --mutate <path>::<text>[::+k] or <path>:<line>] [--pin-ref <ref>] (verify mode accepts no --pr, --slug, --test-gh or --no-sandbox)\n' >&2
        exit 2
    fi
    printf 'usage: record.sh --mode pr|proof --ticket <KEY> --side before|after --ref <sha> --driver-ref <sha> --pr <N> --slug <owner/name> --out <dir> [--no-media] [--no-sandbox] [--test-gh <dir>] [--pin-ref <ref>] [--main-commit <sha>]\n       record.sh --mode pr ... --pr-data <file> [--boat-number <32 hex> [--place boat|instabox]] [--test-machine <file>]   (rented test machine only; no --test-gh, no --no-sandbox; --test-machine needs --pin-ref)\n       record.sh --print-header <driver> | --lint <driver> [--title-file <file>] | --probe <file>\n' >&2
    exit 2
}
print_header() {
    awk '
        !/^#/ { past = 1 }
        match($0, /^# (verify|mutate|tools|capture):/) {
            key = substr($0, 3, RLENGTH - 3)
            if (past || (key in seen && key != "mutate")) { bad = key; exit }
            if (key in seen) again = 1
            seen[key] = 1
            val = substr($0, RLENGTH + 1)
            gsub(/^[ \t]+|[ \t\r]+$/, "", val)
            if (key == "verify" && val ~ /^refactor\t/) { bad = key; exit }
            if (key == "verify") cls = val
            if (key == "mutate" && (val == "" || targets[val]++)) { bad = key; exit }
            out = out key "\t" val "\n"
        }
        END {
            if (bad == "" && again && cls != "refactor") bad = "mutate"
            if (bad != "") { print "EVIDENCE-REFUSED header-invalid " bad > "/dev/stderr"; exit 2 }
            printf "%s", out
        }' "$1"
}
lint_driver() {
    local drv="$1" rc=0 here check out out_rc line header cls
    local -a scan_args
    here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
    command -v node >/dev/null 2>&1 || refuse "tool-missing node"
    for check in driver address; do
        scan_args=(--driver)
        [ "$check" = driver ] || scan_args=(--identity /dev/null)
        out="$(node "$here/secret-scan.mjs" "${scan_args[@]}" "$drv" 2>/dev/null)" && out_rc=0 || out_rc=$?
        case "$out_rc" in
            0) ;;
            1) rc=1; while IFS= read -r line; do printf 'EVIDENCE-REFUSED %s\n' "$line" >&2; done <<<"$out" ;;
            *) refuse "scanner-error" ;;
        esac
    done
    if ! header="$(print_header "$drv" 2>&1)"; then
        printf '%s\n' "$header" >&2
        return 1
    fi
    if [ -n "$title_file" ]; then
        command -v python3 >/dev/null 2>&1 || refuse "tool-missing python3"
        cls="$(printf '%s\n' "$header" | awk -F'\t' '$1 == "verify" { print $2 }')"
        python3 -I -B -c 'import sys
sys.path.insert(0, sys.argv[1])
import verify
title = open(sys.argv[3], encoding="utf-8", errors="replace").read()
sys.exit(0 if verify.fits(sys.argv[2], verify.title_type(title)) else 3)' "$here" "$cls" "$title_file"
        case $? in
            0) ;;
            3) rc=1; printf 'EVIDENCE-REFUSED title-mismatch %s: class %s\n' "$drv" "${cls:-none}" >&2 ;;
            *) refuse "scanner-error" ;;
        esac
    fi
    return "$rc"
}
mask_extra_roots() {
    local p d under
    for p in "$@"; do
        case "$p" in ""|/|/home|/home/*|/root|/root/*|/run|/run/*) continue ;; esac
        under=0
        for d in /mnt /media /srv /var/tmp /opt/himmel; do
            case "$p" in "$d"|"$d"/*) under=1 ;; esac
        done
        [ "$under" -eq 1 ] || printf '%s\n' --tmpfs "$p"
    done
}

case "$(uname -s)" in
    Linux) plat=linux ;;
    Darwin) plat=darwin ;;
    *) refuse "platform: unsupported" ;;
esac
DARWIN_TRACE=none

ticket="" side="" ref="" driver_ref="" pr="" slug="" out="" test_gh="" pin_ref="" main_commit=""
no_media=0 no_sandbox=0 gh_flag=0
expect="" base="" mutate="" header_of="" probe_file="" lint_of="" title_file=""
pr_data="" test_machine="" recorded_on="" pr_data_sha256="" boat_number="" boat_flag=0 place=""
while [ $# -gt 0 ]; do
    case "$1" in
        --mode) [ $# -ge 2 ] || usage; mode="$2"; shift 2 ;;
        --ticket) [ $# -ge 2 ] || usage; ticket="$2"; shift 2 ;;
        --side) [ $# -ge 2 ] || usage; side="$2"; shift 2 ;;
        --ref) [ $# -ge 2 ] || usage; ref="$2"; shift 2 ;;
        --driver-ref) [ $# -ge 2 ] || usage; driver_ref="$2"; shift 2 ;;
        --pr) [ $# -ge 2 ] || usage; gh_flag=1; pr="$2"; shift 2 ;;
        --slug) [ $# -ge 2 ] || usage; gh_flag=1; slug="$2"; shift 2 ;;
        --out) [ $# -ge 2 ] || usage; out="$2"; shift 2 ;;
        --test-gh) [ $# -ge 2 ] || usage; gh_flag=1; test_gh="$2"; shift 2 ;;
        --pin-ref) [ $# -ge 2 ] || usage; pin_ref="$2"; shift 2 ;;
        --main-commit) [ $# -ge 2 ] && [ -n "$2" ] || usage; main_commit="$2"; shift 2 ;;
        --expect) [ $# -ge 2 ] || usage; expect="$2"; shift 2 ;;
        --base) [ $# -ge 2 ] || usage; base="$2"; shift 2 ;;
        --mutate) [ $# -ge 2 ] || usage; mutate="$2"; shift 2 ;;
        --print-header) [ $# -ge 2 ] || usage; header_of="$2"; shift 2 ;;
        --probe) [ $# -ge 2 ] || usage; probe_file="$2"; shift 2 ;;
        --lint) [ $# -ge 2 ] && [ -n "$2" ] || usage; lint_of="$2"; shift 2 ;;
        --title-file) [ $# -ge 2 ] && [ -n "$2" ] || usage; title_file="$2"; shift 2 ;;
        --pr-data) [ $# -ge 2 ] && [ -n "$2" ] || usage; gh_flag=1; pr_data="$2"; shift 2 ;;
        --test-machine) [ $# -ge 2 ] && [ -n "$2" ] || usage; gh_flag=1; test_machine="$2"; shift 2 ;;
        --boat-number) [ $# -ge 2 ] || usage; gh_flag=1; boat_flag=1; boat_number="$2"; shift 2 ;;
        --place) [ $# -ge 2 ] && [ -n "$2" ] || usage; gh_flag=1; place="$2"; shift 2 ;;
        --no-media) no_media=1; shift ;;
        --no-sandbox) no_sandbox=1; shift ;;
        *) usage ;;
    esac
done
if [ -n "$header_of" ]; then
    [ -f "$header_of" ] || refuse "driver-missing $header_of"
    print_header "$header_of"
    exit $?
fi
if [ -n "$lint_of" ]; then
    [ -f "$lint_of" ] || refuse "driver-missing $lint_of"
    [ -z "$title_file" ] || [ -r "$title_file" ] || refuse "title-unreadable $title_file"
    lint_driver "$lint_of"
    exit $?
fi
[ -z "$title_file" ] || usage
[ -z "$pin_ref" ] || [[ $pin_ref =~ ^[A-Za-z0-9._/@^~-]+$ ]] || usage
[ -z "$main_commit" ] || { [[ $main_commit =~ ^[0-9a-f]{40}$ ]] && [ -z "$pin_ref" ] && [ "$mode" != verify ]; } || usage
if [ -z "$probe_file" ]; then
    case "$mode" in pr|proof|verify) ;; *) usage ;; esac
    [[ $ticket =~ ^[A-Z][A-Z0-9]*-[0-9]+$ ]] || usage
    [[ $ref =~ ^[0-9a-f]{40}$ ]] || usage
    [[ $driver_ref =~ ^[0-9a-f]{40}$ ]] || usage
    [ -n "$out" ] || usage
    if [ "$mode" = verify ]; then
        [ "$gh_flag" -eq 0 ] && [ "$no_sandbox" -eq 0 ] || usage
        case "$side" in before|after|mutant) ;; *) usage ;; esac
        case "$expect" in holds|fails) ;; *) usage ;; esac
        if [ "$side" = mutant ]; then
            [[ $base =~ ^[0-9a-f]{40}$ ]] && [ -n "$mutate" ] || usage
        else
            [ -z "$base$mutate" ] || usage
        fi
        no_media=1
    else
        [ -z "$expect$base$mutate" ] || usage
        case "$side" in before|after) ;; *) usage ;; esac
        [[ $pr =~ ^[0-9]+$ ]] || usage
        [[ $slug =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] || usage
        if [ "$mode" = proof ]; then
            [ "$side" = after ] && [ "$no_media" -eq 1 ] || usage
        fi
        if [ -n "$pr_data" ]; then
            [ "$mode" = pr ] && [ -z "$test_gh" ] && [ "$no_sandbox" -eq 0 ] || usage
        fi
        [ "$boat_flag" -eq 0 ] || { [ -n "$pr_data" ] && [[ $boat_number =~ ^[0-9a-f]{32}$ ]]; } || usage
        [ -z "$place" ] || { [ "$boat_flag" -eq 1 ] && { [ "$place" = boat ] || [ "$place" = instabox ]; }; } || usage
        [ -z "$test_machine" ] || { [ -n "$pr_data" ] && [ -n "$pin_ref" ]; } || usage
        if [ -n "$test_gh" ]; then
            [[ $slug =~ ^fixture-[A-Za-z0-9._-]+/fixture-[A-Za-z0-9._-]+$ ]] || refuse "invalid-test-gh"
            [[ $ticket =~ ^TEST-[0-9]+$ ]] || refuse "invalid-test-gh"
        fi
        [ "$no_sandbox" -eq 0 ] || [ -n "$test_gh" ] || refuse "no-sandbox-needs-test-gh"
    fi
fi
case "$out" in /*) ;; *) out="$PWD/$out" ;; esac

if [ -n "$pr_data" ]; then
    machine="${test_machine:-/sys/class/dmi/id/product_name}"
    if [ -n "$boat_number" ]; then
        [ "$plat" = linux ] && [ ! -e "$machine" ] || refuse "machine-not-rented"
        recorded_on="${place:-boat}"
    else
        product=""
        IFS= read -r product 2>/dev/null < "$machine" || true
        case "$product" in
            "Google Compute Engine") recorded_on=google ;;
            *) refuse "machine-not-rented" ;;
        esac
    fi
fi

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(git -C "$HERE" rev-parse --show-toplevel 2>/dev/null)" || ROOT=""
[ -n "$ROOT" ] || refuse "toolchain-not-main scripts/evidence/record.sh"

default_pin=refs/remotes/origin/main
pin="${pin_ref:-$default_pin}"
git -C "$ROOT" rev-parse -q --verify "$pin^{commit}" >/dev/null 2>&1 || refuse "toolchain-not-main $pin"
pin_commit="$(git -C "$ROOT" rev-parse "$pin^{commit}")"
[ -z "$main_commit" ] || git -C "$ROOT" merge-base --is-ancestor "$main_commit" "$pin_commit" 2>/dev/null \
    || refuse "toolchain-not-main $main_commit"
pin_extra=""
[ "$plat" != darwin ] || pin_extra="scripts/evidence/pty-record.py scripts/evidence/macos-sandbox.sb"
for p in scripts/evidence/record.sh scripts/evidence/render.mjs scripts/evidence/secret-scan.mjs scripts/evidence/gate.sh \
    scripts/evidence/compose.mjs scripts/evidence/publish.sh scripts/evidence/prove.sh \
    scripts/handover/chief-kit/redact.mjs scripts/handover/chief-kit/bucket-gitleaks.sh scripts/guardrails/leak-classes.sh \
    scripts/lib/session-lane.sh scripts/lib/himmel-tmp.sh scripts/evidence/opened-trace.py scripts/evidence/mutate-resolve.awk .gitleaks.toml \
    $pin_extra; do
    here_has=0
    [ -e "$ROOT/$p" ] && here_has=1
    pin_blob="$(git -C "$ROOT" rev-parse -q --verify "$pin_commit:$p" 2>/dev/null)" || pin_blob=""
    [ -z "$main_commit" ] || [ "$(git -C "$ROOT" rev-parse -q --verify "$main_commit:$p" 2>/dev/null)" = "$pin_blob" ] \
        || refuse "toolchain-not-main $p"
    [ "$here_has" -eq 0 ] && [ -z "$pin_blob" ] && continue
    [ "$here_has" -eq 1 ] && [ -n "$pin_blob" ] || refuse "toolchain-not-main $p"
    [ "$(git -C "$ROOT" hash-object --no-filters -- "$ROOT/$p" 2>/dev/null)" = "$pin_blob" ] || refuse "toolchain-not-main $p"
done
if [ -n "$pin_ref" ] && [ "$pin_ref" != "$default_pin" ]; then toolchain="test"; else toolchain="main@${main_commit:-$pin_commit}"; fi
test_flag=false
{ [ -n "$test_gh" ] || [ "$no_sandbox" -eq 1 ] || [ -n "$pin_ref" ]; } && test_flag=true

sys_tool() {
    local d dirs="/usr/bin /bin"
    [ "$plat" != darwin ] || dirs="/opt/homebrew/bin /usr/bin /bin"
    for d in $dirs; do
        [ -x "$d/$1" ] && { printf '%s\n' "$d/$1"; return 0; }
    done
    return 1
}
now_ms() {
    if [ "$plat" = darwin ]; then
        "$PYTHON" -I -c 'import time; print(time.time_ns() // 1000000)'
    else
        date +%s%3N
    fi
}
darwin_profile() { printf '%s\n' "$ROOT/scripts/evidence/macos-sandbox.sb"; }
need_sandbox() {
    if [ "$plat" = darwin ]; then
        SANDBOX_EXEC="$(sys_tool sandbox-exec)" || refuse "no-sandbox-available"
        [ -f "$(darwin_profile)" ] || refuse "no-sandbox-available"
        REALPATH="$(sys_tool realpath)" || refuse "no-sandbox-available"
        [ -z "${run:-}" ] || [ "$("$REALPATH" "$run" 2>/dev/null)" = "$run" ] || refuse "no-sandbox-available"
        wrap=()
        return 0
    fi
    SYSTEMD_RUN="$(sys_tool systemd-run)" || refuse "no-sandbox-available"
    BWRAP="$(sys_tool bwrap)" || refuse "no-sandbox-available"
    "$BWRAP" --ro-bind / / true >/dev/null 2>&1 || refuse "no-sandbox-available"
    "$SYSTEMD_RUN" --user --scope --quiet true >/dev/null 2>&1 || refuse "no-sandbox-available"
    wrap=("$SYSTEMD_RUN" --user --scope --quiet -p TasksMax=512 -p MemoryMax=4G --)
}
sandbox_base() {
    local d real_home common arg
    bwrap_args=(
        --ro-bind / / --dev /dev --proc /proc
        --tmpfs /home --tmpfs /root --tmpfs /run
        --tmpfs /tmp
    )
    for d in /mnt /media /srv /var/tmp /opt/himmel; do
        [ -d "$d" ] && bwrap_args+=(--tmpfs "$d")
    done
    real_home="$(cd "${HOME:-/}" 2>/dev/null && pwd -P)"
    case "$real_home" in ""|/|/home|/home/*|/root|/root/*) ;; *) bwrap_args+=(--tmpfs "$real_home") ;; esac
    common="$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || refuse "no-sandbox-available"
    while IFS= read -r arg; do bwrap_args+=("$arg"); done < <(mask_extra_roots "$ROOT" "$(dirname "$common")")
}
if [ -n "$probe_file" ]; then
    [ "$plat" = linux ] || refuse "no-sandbox-available"
    [ -f "$probe_file" ] && [ ! -L "$probe_file" ] || refuse "probe-failed"
    probe_file="$(cd "$(dirname "$probe_file")" && pwd -P)/$(basename "$probe_file")"
    sys_tool ffprobe >/dev/null || refuse "tool-missing ffprobe"
    TIMEOUT="$(sys_tool timeout)" || refuse "tool-missing timeout"
    need_sandbox
    sandbox_base
    bwrap_args+=(--ro-bind "$probe_file" /run/evidence/probe --unshare-net --unshare-pid --unshare-ipc --unshare-uts
        --die-with-parent --new-session --clearenv --setenv PATH /usr/bin:/bin)
    probe_out="$("${wrap[@]}" "$TIMEOUT" --kill-after=5 10 "$BWRAP" "${bwrap_args[@]}" ffprobe -v error -count_packets \
        -select_streams v:0 -show_entries stream=width,height -of csv=p=0:s=x /run/evidence/probe 2>&1)" || refuse "probe-failed"
    [[ $probe_out =~ ^[1-9][0-9]*x[1-9][0-9]*$ ]] || refuse "probe-failed"
    printf '%s\n' "$probe_out"
    exit 0
fi
for t in node gitleaks git; do command -v "$t" >/dev/null 2>&1 || refuse "tool-missing $t"; done
if [ "$plat" = darwin ]; then
    TIMEOUT="$(sys_tool timeout || sys_tool gtimeout)" || refuse "tool-missing timeout"
    for t in git python3; do
        tool_bin=""
        for d in /opt/homebrew/bin /usr/bin; do
            [ -x "$d/$t" ] && "$d/$t" --version >/dev/null 2>&1 && { tool_bin="$d/$t"; break; }
        done
        [ -n "$tool_bin" ] || refuse "tool-missing $t"
    done
    PYTHON="$(sys_tool python3)"
    GUEST_BASH="$(sys_tool bash)" || refuse "tool-missing bash"
else
    TIMEOUT="$(sys_tool timeout)" || refuse "tool-missing timeout"
    SCRIPT="$(sys_tool script)" || refuse "tool-missing script"
    [ "$mode" != verify ] || command -v python3 >/dev/null 2>&1 || refuse "trace-unavailable"
    script_help="$("$SCRIPT" --help 2>&1)"
    case "$script_help" in *log-timing*) ;; *) refuse "tool-missing script" ;; esac
fi
FFMPEG="${EVIDENCE_FFMPEG:-ffmpeg}"
if [ "$no_media" -eq 0 ]; then
    command -v "$FFMPEG" >/dev/null 2>&1 || refuse "tool-missing ffmpeg"
    command -v ffprobe >/dev/null 2>&1 || refuse "tool-missing ffprobe"
fi

real_dir=""
if [ -n "$test_gh" ]; then
    bases=()
    for val in "${TMPDIR:-}" "${EVIDENCE_RUN_DIR:-}"; do
        [ -n "$val" ] && [ -d "$val" ] || continue
        base="$(cd "$val" 2>/dev/null && pwd -P)"
        [ -n "$base" ] && [ "$base" != "/" ] && bases+=("$base")
    done
    [ "${#bases[@]}" -gt 0 ] || refuse "invalid-test-gh"
    [ -n "$test_gh" ] && [ -d "$test_gh" ] && [ ! -L "$test_gh" ] || refuse "invalid-test-gh"
    real_dir="$(cd "$test_gh" 2>/dev/null && pwd -P)"
    inside=0
    for base in "${bases[@]}"; do
        case "$real_dir" in "$base"/*) inside=1 ;; esac
    done
    [ "$inside" -eq 1 ] || refuse "invalid-test-gh"
    bad_entries="$(find "$real_dir" \( -type l -o \( -type f \( -perm -u+x -o -perm -g+x -o -perm -o+x \) \) -o \( ! -type d ! -type f \) \) 2>/dev/null)" || refuse "invalid-test-gh"
    [ -z "$bad_entries" ] || refuse "invalid-test-gh"
fi

# shellcheck source=../lib/himmel-tmp.sh
. "$ROOT/scripts/lib/himmel-tmp.sh"
run="" out_dirty=0 trace_pid="" shot_pids=()
drop_out() {
    rm -rf -- "$out/frames" "$out/final.txt" "$out/transcript.txt" "$out/screenshot.png" "$out/recording.mp4" "$out/side.json" "$out/opened.txt"
}
cleanup() {
    local rc=$?
    [ -z "$trace_pid" ] || kill -KILL "$trace_pid" 2>/dev/null
    for sp in ${shot_pids[@]+"${shot_pids[@]}"}; do pkill -KILL -P "$sp" 2>/dev/null; kill -KILL "$sp" 2>/dev/null; done
    if [ -n "${run:-}" ] && [ -d "$run" ] && [ ! -L "$run" ] && [ -O "$run" ]; then
        find "$run" -type d -exec chmod u+rwx -- {} \; 2>/dev/null || true
        find "$run" ! -type l -exec chmod u+rwX -- {} + 2>/dev/null || true
        rm -rf -- "$run"
    fi
    if [ "$out_dirty" -eq 1 ] && [ "$rc" -ne 0 ]; then drop_out; fi
    return "$rc"
}
trap cleanup EXIT
trap 'exit 130' HUP INT TERM

if [ -n "${EVIDENCE_RUN_DIR:-}" ]; then
    himmel_tmp_ram "$EVIDENCE_RUN_DIR" && refuse "scratch-unavailable"
    { [ -d "$EVIDENCE_RUN_DIR" ] || (umask 077 && mkdir -p "$EVIDENCE_RUN_DIR") 2>/dev/null; } || refuse "scratch-unavailable"
    run_root="$(cd "$EVIDENCE_RUN_DIR" 2>/dev/null && pwd -P)"
    [ -n "$run_root" ] && [ -d "$EVIDENCE_RUN_DIR" ] && [ ! -L "$EVIDENCE_RUN_DIR" ] && [ -O "$run_root" ] && ! himmel_tmp_ram "$run_root" || refuse "scratch-unavailable"
else
    tmp_base="$(himmel_tmp_root)" || refuse "scratch-unavailable"
    (umask 077 && mkdir -p "$tmp_base/evidence") 2>/dev/null || refuse "scratch-unavailable"
    [ -d "$tmp_base/evidence" ] && [ ! -L "$tmp_base/evidence" ] && [ -O "$tmp_base/evidence" ] || refuse "scratch-unavailable"
    run_root="$(cd "$tmp_base/evidence" 2>/dev/null && pwd -P)"
    [ -n "$run_root" ] && [ -O "$run_root" ] && ! himmel_tmp_ram "$run_root" || refuse "scratch-unavailable"
fi
raw_run="$(mktemp -d "${run_root%/}/himmel-evidence.XXXXXX" 2>/dev/null)" || raw_run="" # prim-ok: run_root was just checked to be an owned disk dir
run="$raw_run"
[ -n "$raw_run" ] && [ -d "$raw_run" ] && [ ! -L "$raw_run" ] && [ -O "$raw_run" ] || refuse "scratch-unavailable"
canon_run="$(cd "$raw_run" 2>/dev/null && pwd -P)"
[ -n "$canon_run" ] && [ -O "$canon_run" ] && ! himmel_tmp_ram "$canon_run" || refuse "scratch-unavailable"
run="$canon_run"
(umask 077 && mkdir "$run/scratch" "$run/ev" "$run/work" "$run/home" "$run/tmp") 2>/dev/null || refuse "scratch-unavailable"
[ -d "$run/scratch" ] && [ ! -L "$run/scratch" ] && [ -O "$run/scratch" ] || refuse "scratch-unavailable"
export TMPDIR="$run/scratch"

relay() {
    local line="${1%%$'\n'*}"
    case "$line" in
        "EVIDENCE-REFUSED "*) refuse "${line#EVIDENCE-REFUSED }" 1 ;;
        *) refuse "${2:-scanner-error}" 2 ;;
    esac
}

cat > "$run/scratch/gh-read.mjs" <<'JS'
import { readFileSync, appendFileSync } from 'node:fs';
import { join } from 'node:path';
const [dir, pr, slug] = process.argv.slice(2);
appendFileSync(join(dir, 'calls.jsonl'), `${JSON.stringify({ op: 'pr_view', pr: Number(pr), slug })}\n`);
process.stdout.write(readFileSync(join(dir, 'pr.json'), 'utf8'));
JS
cat > "$run/scratch/pr-fields.mjs" <<'JS'
let s = '';
process.stdin.on('data', (d) => { s += d; }).on('end', () => {
    try {
        const j = JSON.parse(s);
        const f = (v) => (typeof v === 'string' ? v : '');
        process.stdout.write(`${[f(j.state), j.isCrossRepository === true ? 'true' : 'false', f(j.baseRefOid), f(j.headRefOid), f(j.mergeCommit && j.mergeCommit.oid), f(j.title).split('\n')[0]].join('\n')}\n`);
    } catch { process.exit(1); }
});
JS
cat > "$run/scratch/pr-data.mjs" <<'JS'
import { readFileSync } from 'node:fs';
import { createHash } from 'node:crypto';
const [file, pr, slug] = process.argv.slice(2);
try {
    const bytes = readFileSync(file);
    const j = JSON.parse(bytes.toString('utf8'));
    const hex = (v) => typeof v === 'string' && /^[0-9a-f]{40}$/.test(v);
    const ok = j !== null && typeof j === 'object' && !Array.isArray(j)
        && j.number === Number(pr) && typeof j.url === 'string' && j.url.toLowerCase() === `https://github.com/${slug}/pull/${pr}`.toLowerCase()
        && typeof j.state === 'string' && typeof j.isCrossRepository === 'boolean' && hex(j.baseRefOid) && hex(j.headRefOid) && 'mergeCommit' in j;
    if (!ok) process.exit(1);
    process.stdout.write(`${createHash('sha256').update(bytes).digest('hex')}\n${JSON.stringify(j)}\n`);
} catch { process.exit(1); }
JS
cat > "$run/scratch/evh.mjs" <<'JS'
import { readFileSync, readdirSync, writeFileSync, existsSync } from 'node:fs';
import { createHash } from 'node:crypto';
import { join } from 'node:path';
const [cmd, out, ...rest] = process.argv.slice(2);
const sha = (p) => createHash('sha256').update(readFileSync(p)).digest('hex');
const fileHash = (n) => (existsSync(join(out, n)) ? sha(join(out, n)) : null);
const textHashes = () => {
    const frames = {};
    for (const f of readdirSync(join(out, 'frames')).filter((n) => /^[0-9]{5}\.txt$/.test(n)).sort()) frames[f] = sha(join(out, 'frames', f));
    return { 'final.txt': sha(join(out, 'final.txt')), frames };
};
if (cmd === 'hash') {
    process.stdout.write(`${JSON.stringify({ ...textHashes(), 'transcript.txt': sha(join(out, 'transcript.txt')) })}\n`);
} else if (cmd === 'side') {
    const kv = {};
    for (const a of rest) { const i = a.indexOf('='); kv[a.slice(0, i)] = a.slice(i + 1); }
    const notShown = readFileSync(kv.driver_file, 'utf8').split('\n').map((l) => /^# not-shown:\s*(.*)$/.exec(l)).filter(Boolean).map((m) => m[1].trim());
    const side = {
        schema: 1, mode: kv.mode, side: kv.side, recorded_at: kv.recorded_at, ref: kv.ref,
        driver_path: kv.driver_path, driver_blob: kv.driver_blob, not_shown: notShown,
        exit: Number(kv.exit), claim: kv.claim, duration_ms: Number(kv.duration_ms), size: kv.size,
        sandbox: kv.sandbox, toolchain: kv.toolchain, test: kv.test === 'true',
        stable: kv.stable === '1' ? { captures: 2, gap_ms: 500, byte_identical: true } : null,
        text_hashes: textHashes(),
        tools: (kv.tools || '').split(' ').filter(Boolean),
        platform: kv.platform, ...(kv.platform === 'darwin' && kv.trace ? { trace: kv.trace } : {}),
        ...(kv.recorded_on ? { recorded_on: kv.recorded_on, pr_data_sha256: kv.pr_data_sha256 } : {}),
        ...(kv.boat_number ? { boat_number: kv.boat_number } : {}),
        ...(kv.side === 'mutant' ? { mutate: kv.mutate } : {}),
        ...(kv.mode === 'verify' && kv.platform !== 'darwin' ? { opened_sha256: sha(join(out, 'opened.txt')) } : {}),
        files: { 'transcript.txt': fileHash('transcript.txt'), 'screenshot.png': fileHash('screenshot.png'), 'recording.mp4': fileHash('recording.mp4') },
    };
    writeFileSync(join(out, 'side.json'), `${JSON.stringify(side, null, 2)}\n`);
}
JS

if [ "$no_sandbox" -eq 0 ] && [ "$mode" != verify ]; then
    if [ -n "$pr_data" ]; then
        [ -f "$pr_data" ] || refuse "pr-metadata-unavailable"
        data_out="$(node "$run/scratch/pr-data.mjs" "$pr_data" "$pr" "$slug" 2>/dev/null)" || refuse "pr-metadata-unavailable"
        { IFS= read -r pr_data_sha256; IFS= read -r pr_json; } <<<"$data_out"
    elif [ -n "$test_gh" ]; then
        pr_json="$(env -i HOME="$run/home" PATH="$PATH" node "$run/scratch/gh-read.mjs" "$real_dir" "$pr" "$slug" 2>/dev/null)" || refuse "pr-metadata-unavailable"
    else
        GH_BIN=""
        for g in /usr/bin/gh /usr/local/bin/gh /bin/gh; do
            [ -x "$g" ] && { GH_BIN="$g"; break; }
        done
        [ -n "$GH_BIN" ] || refuse "tool-missing gh"
        pr_json="$("$GH_BIN" pr view "$pr" --repo "$slug" --json state,isCrossRepository,baseRefOid,headRefOid,mergeCommit,title 2>/dev/null)" || refuse "pr-metadata-unavailable"
    fi
    pr_fields="$(printf '%s' "$pr_json" | node "$run/scratch/pr-fields.mjs" 2>/dev/null)" || refuse "pr-metadata-unavailable"
    { IFS= read -r pr_state; IFS= read -r pr_cross; IFS= read -r pr_base; IFS= read -r pr_head; IFS= read -r pr_merge; IFS= read -r pr_title; } <<<"$pr_fields"
    [ "$pr_cross" != true ] || refuse "fork-pr"
    if [ "$mode" = pr ]; then
        want_ref="$pr_head"
        [ "$side" = before ] && want_ref="$pr_base"
        [ -n "$want_ref" ] && [ "$ref" = "$want_ref" ] && [ "$driver_ref" = "$pr_head" ] || refuse "ref-mismatch"
    else
        [ "$pr_state" = MERGED ] || refuse "not-merged"
        [ -n "$pr_merge" ] && [ "$ref" = "$pr_merge" ] && [ "$driver_ref" = "$pr_merge" ] || refuse "ref-mismatch"
        git -C "$ROOT" merge-base --is-ancestor "$ref" refs/remotes/origin/main 2>/dev/null || refuse "ref-mismatch"
    fi
fi

project="$(printf '%s' "${ticket%%-*}" | tr '[:upper:]' '[:lower:]')"
number="${ticket#*-}"
driver_path="$DRIVERS/$project/$number.sh"
git -C "$ROOT" show "$driver_ref:$driver_path" > "$run/ev/driver.sh" 2>/dev/null || refuse "driver-missing $driver_path"
driver_blob="$(git -C "$ROOT" rev-parse "$driver_ref:$driver_path")"
sc_out="$(node "$ROOT/scripts/evidence/secret-scan.mjs" --driver "$run/ev/driver.sh" 2>/dev/null)" && sc_rc=0 || sc_rc=$?
case "$sc_rc" in
    0) ;;
    1) sc_first="${sc_out%%$'\n'*}"; sc_at="$run/ev/driver.sh"; refuse "${sc_first//"$sc_at"/$driver_path}" 1 ;;
    *) refuse "scanner-error" ;;
esac
header="$(print_header "$run/ev/driver.sh" 2>&1)" || refuse "${header#EVIDENCE-REFUSED }"
drv_class="$(printf '%s\n' "$header" | awk -F'\t' '$1 == "verify" { print $2 }')"
if [ "$mode" = pr ] && [ "$drv_class" = refactor ]; then
    title_type="${pr_title:-}"
    title_type="${title_type#"${title_type%%[![:space:]]*}"}"
    title_type="$(printf '%s' "${title_type%%[(\!:]*}" | tr '[:upper:]' '[:lower:]')"
    case "$title_type" in fix|feat) refuse "title-mismatch" ;; esac
fi
cp "$run/ev/driver.sh" "$run/scratch/driver.header" &&
    sed 's/^# mutate:.*/#/' "$run/ev/driver.sh" > "$run/scratch/driver.blank" &&
    mv "$run/scratch/driver.blank" "$run/ev/driver.sh" || refuse "scratch-unavailable"
read -r -a tool_list <<<"$(printf '%s\n' "$header" | awk -F'\t' '$1 == "tools" { sub(/^tools\t/, ""); print }')"
bun_bin="" tools=""
for t in ${tool_list[@]+"${tool_list[@]}"}; do
    case "$t" in
        bun)
            if [ "$plat" = darwin ]; then bun_bin="$(sys_tool bun)"; else bun_bin="$(command -v bun)"; fi
            [ -n "$bun_bin" ] && [ -x "$bun_bin" ] || refuse "tool-missing bun"
            tools="bun" ;;
        *) refuse "tool-missing $t" ;;
    esac
done
claim_text="$(sed -n 's/^# evidence:[[:space:]]*//p' "$run/ev/driver.sh" | head -n 1)"
size="$(sed -n 's/^# size:[[:space:]]*\([0-9][0-9]*x[0-9][0-9]*\)[[:space:]]*$/\1/p' "$run/ev/driver.sh" | head -n 1)"
size="${size:-160x45}"
cols="${size%x*}" rows="${size#*x}"

git -C "$ROOT" archive --format=tar "$ref" 2>/dev/null | tar -x -C "$run/work" 2>/dev/null || refuse "checkout-failed"
if [ "$drv_class" = refactor ]; then
    part="$run/work"
    IFS=/ read -r -a parts <<<"$driver_path"
    for p in "${parts[@]}"; do
        part="$part/$p"
        [ ! -L "$part" ] || refuse "checkout-failed"
    done
    mkdir -p "$run/work/${driver_path%/*}" && rm -f "$run/work/$driver_path" && cp "$run/ev/driver.sh" "$run/work/$driver_path" || refuse "checkout-failed"
fi

mutated_at=""
crash_line() {
    local found=""
    found="$(tr -d '\r' | LC_ALL=C sed $'s/\x1b\\[[0-9;]*[mK]//g' | LC_ALL=C grep -aE -m1 ': line [0-9]+: (.*: unbound variable|.*: command not found|syntax error|unexpected EOF)|: [0-9]+: ([^:]+: (not found|parameter not set)$|Syntax error: )|^(NameError|UnboundLocalError|ReferenceError): ')"
    printf '%s' "$found"
}
apply_mutant() {
    local path="${mutate%%:*}" line entry status body bun numstat has_runtime="" with="" other="" same=0
    [[ $path =~ ^[A-Za-z0-9_./-]+$ && $path != /* && /$path/ != */../* ]] || refuse "mutate-invalid"
    entry="$(git -C "$ROOT" -c core.quotePath=false ls-tree --full-tree "$ref" -- "$path" 2>/dev/null)"
    case "$entry" in "100644 "*|"100755 "*) ;; *) refuse "mutate-invalid" ;; esac
    [ "${entry#*$'\t'}" = "$path" ] && [ -f "$run/work/$path" ] && [ ! -L "$run/work/$path" ] || refuse "mutate-invalid"
    line="$(MUT_VALUE="$mutate" awk -f "$HERE/mutate-resolve.awk" "$run/work/$path")" || refuse "mutate-invalid"
    status="$(git -C "$ROOT" -c core.quotePath=false diff --name-status -M "$base" "$ref" 2>/dev/null \
        | awk -F'\t' -v p="$path" '$NF == p { print substr($1, 1, 1) }')"
    case "$status" in
        A|R) ;;
        M)
            numstat="$(git -C "$ROOT" -c core.quotePath=false diff --numstat -M "$base" "$ref" 2>/dev/null)" || refuse "mutate-invalid"
            has_runtime="$(awk -F'\t' '
                $3 !~ /^(scripts\/evidence\/drivers\/|\.github\/)|\.(md|txt)$|(^|\/)(test-[^\/]*\.sh|test_[^\/]*\.py)$|(^|\/)(tests?|fixtures|testdata)\/|\.test\.[A-Za-z0-9]+$/ && $1 != "0" { f = 1 }
                END { print f ? "yes" : "no" }' <<<"$numstat")" || refuse "mutate-invalid"
            case "$has_runtime" in
                yes)
                    git -C "$ROOT" diff -U0 --no-ext-diff --no-textconv "$base" "$ref" -- ":(literal)$path" | awk -v n="$line" '
                        /^@@ / { split($3, r, ","); s = substr(r[1], 2) + 0; c = (r[2] == "" ? 1 : r[2] + 0); if (n + 0 >= s && n + 0 < s + c) f = 1 }
                        END { exit f ? 0 : 1 }' || refuse "mutate-invalid" ;;
                no) ;;
                *) refuse "mutate-invalid" ;;
            esac ;;
        *) refuse "mutate-invalid" ;;
    esac
    body="$(awk -v n="$line" 'NR == n + 0 { print; f = 1 } END { exit f ? 0 : 1 }' "$run/work/$path")" || refuse "mutate-invalid"
    body="${body//[[:space:]]/}"
    case "$path" in *.sh|*.py) body="${body%%#*}" ;; *.tsv) case "$body" in \#*) body="" ;; esac ;; *.json) case "$body" in '['|']'|'},'|'],') body="" ;; esac ;; esac
    case "$body" in ''|'fi'|'done'|'esac'|'then'|'else'|'else:'|'finally:'|'except:'|'do'|'{'|'}'|'('|')'|';;') refuse "mutate-invalid" ;; esac
    mutated_at="$path:$line"
    if [ -f "$run/scratch/driver.header" ]; then
        while IFS= read -r other; do
            [ "${other%%:*}" = "$path" ] || continue
            other="$(MUT_VALUE="$other" awk -f "$HERE/mutate-resolve.awk" "$run/work/$path" 2>/dev/null)" || continue
            [ "$other" != "$line" ] || same=$((same + 1))
        done < <(sed -n -e 's/[[:space:]]*$//' -e 's/^# mutate:[[:space:]]*//p' "$run/scratch/driver.header")
        [ "$same" -le 1 ] || refuse "header-invalid mutate: two targets are the same line, $mutated_at"
        with="$(MUT_VALUE="$mutate" awk '
            hit { if (sub(/^# mutate-with:[ \t]*/, "")) { sub(/[ \t\r]+$/, ""); print } exit }
            sub(/^# mutate:[ \t]*/, "") { sub(/[ \t\r]+$/, ""); if ($0 == ENVIRON["MUT_VALUE"]) hit = 1 }' "$run/scratch/driver.header")" || refuse "mutate-invalid"
    fi
    [ -z "$with" ] || printf 'EVIDENCE-MUTANT %s replaced with: %s\n' "$mutated_at" "$with"
    { MUT_WITH="$with" awk -v n="$line" 'NR == n + 0 { if (ENVIRON["MUT_WITH"] == "") print ""; else { match($0, /^[ \t]*/); print substr($0, 1, RLENGTH) ENVIRON["MUT_WITH"] } next } { print }' "$run/work/$path" > "$run/scratch/mutant" \
        && cat "$run/scratch/mutant" > "$run/work/$path"; } || refuse "scratch-unavailable"
    case "$path" in
        *.sh) bash -n "$run/work/$path" >/dev/null 2>&1 ;;
        *.py) python3 -I -X "pycache_prefix=$run/scratch/pyc" -m py_compile "$run/work/$path" >/dev/null 2>&1 ;;
        *.mjs|*.js|*.cjs) node --check "$run/work/$path" >/dev/null 2>&1 ;;
        *.ts|*.tsx|*.jsx)
            if [ "$plat" = darwin ]; then
                bun="$(sys_tool bun)" || refuse "tool-missing bun"
                (cd "$run/work" && "$TIMEOUT" --kill-after=5 60 "$SANDBOX_EXEC" -f "$(darwin_profile)" -D "RUN=$run" \
                    /usr/bin/env -i "HOME=$run/home" "TMPDIR=$run/tmp" "PATH=$guest_path" "$bun" build --no-bundle "./$path" >/dev/null 2>&1)
            else
                bun="$(command -v bun)" || refuse "tool-missing bun"
                "$TIMEOUT" --kill-after=5 60 "$BWRAP" "${bwrap_args[@]}" --ro-bind "$run/work" /run/work --ro-bind "$bun" /run/tools/bin/bun \
                    --chdir /run/work --unshare-net --unshare-pid --unshare-ipc --unshare-uts --die-with-parent --new-session \
                    --clearenv --setenv PATH /run/tools/bin:/usr/bin:/bin /run/tools/bin/bun build --no-bundle "./$path" >/dev/null 2>&1
            fi ;;
        *.json) python3 -I -c 'import json, sys; json.load(open(sys.argv[1], encoding="utf-8"), parse_constant=sys.exit)' "$run/work/$path" >/dev/null 2>&1 ;;
        *.go) command -v gofmt >/dev/null 2>&1 || refuse "tool-missing gofmt"; gofmt -e "$run/work/$path" >/dev/null 2>&1 ;;
        *.css|*.html|*.tsv) true ;;
        *) false ;;
    esac || refuse "mutate-invalid"
}

guest_path=/usr/local/bin:/usr/bin:/bin
if [ "$plat" = darwin ]; then
    guest_path=/opt/homebrew/bin:/usr/bin:/bin
    if [ "$no_sandbox" -eq 0 ]; then
        need_sandbox
        [ "$side" != mutant ] || apply_mutant
        sandbox="sandbox-exec"
    else
        [ -z "$bun_bin" ] || guest_path="$(dirname "$bun_bin"):$guest_path"
        wrap=()
        sandbox=none
    fi
    inner="cd $(printf '%q' "$run/work") && exec $(printf '%q' "$GUEST_BASH") $(printf '%q' "$run/ev/driver.sh")"
    guest_env=("HOME=$run/home" HIMMEL_POLICY_FOLLOWS_HOME=1 "TMPDIR=$run/tmp" "PATH=$guest_path" LANG=en_US.UTF-8 TERM=xterm-256color
        "COLUMNS=$cols" "LINES=$rows" USER=evidence LOGNAME=evidence "EVIDENCE_REPO=$run/work")
    if [ "$no_sandbox" -eq 0 ]; then
        rec_cmd=("$SANDBOX_EXEC" -f "$(darwin_profile)" -D "RUN=$run" /usr/bin/env -i "${guest_env[@]}" "$GUEST_BASH" -c "$inner")
    else
        rec_cmd=(/usr/bin/env -i "${guest_env[@]}" "$GUEST_BASH" -c "$inner")
    fi
elif [ "$no_sandbox" -eq 0 ]; then
    need_sandbox
    sandbox_base
    [ "$side" != mutant ] || apply_mutant
    if [ -n "$bun_bin" ]; then
        bwrap_args+=(--ro-bind "$bun_bin" /run/tools/bin/bun)
        guest_path="/run/tools/bin:$guest_path"
    fi
    bwrap_args+=(
        --bind "$run/work" /home/work --bind "$run/home" /home/evidence --ro-bind "$run/ev" /run/evidence # leak-allow: home-path | env-literal-ok: fixed guest mount points
        --bind "$run/tmp" /tmp
        --chdir /home/work --unshare-net --unshare-pid --unshare-ipc --unshare-uts --hostname evidence # leak-allow: home-path | env-literal-ok: fixed guest mount point
        --die-with-parent --new-session --clearenv
        --setenv PATH "$guest_path" --setenv LANG C.UTF-8 --setenv TERM xterm-256color
        --setenv COLUMNS "$cols" --setenv LINES "$rows" --setenv HOME /home/evidence --setenv USER evidence --setenv LOGNAME evidence # leak-allow: home-path | env-literal-ok: fixed guest home
        --setenv TMPDIR /tmp
        --setenv HIMMEL_POLICY_FOLLOWS_HOME 1
        --setenv EVIDENCE_REPO /home/work # leak-allow: home-path | env-literal-ok: fixed guest mount point
    )
    inner="stty cols $cols rows $rows; exec bash /run/evidence/driver.sh"
    cmd_str="$(printf '%q ' "$BWRAP" "${bwrap_args[@]}")bash -c $(printf '%q' "$inner")"
    sandbox=bwrap
else
    [ -z "$bun_bin" ] || guest_path="$(dirname "$bun_bin"):$guest_path"
    inner="cd $(printf '%q' "$run/work") && stty cols $cols rows $rows; exec bash $(printf '%q' "$run/ev/driver.sh")"
    cmd_str="$(printf '%q ' /usr/bin/env -i "HOME=$run/home" HIMMEL_POLICY_FOLLOWS_HOME=1 "TMPDIR=$run/tmp" "PATH=$guest_path" LANG=C.UTF-8 TERM=xterm-256color \
        "COLUMNS=$cols" "LINES=$rows" USER=evidence LOGNAME=evidence "EVIDENCE_REPO=$run/work" /bin/bash)-c $(printf '%q' "$inner")"
    wrap=()
    sandbox=none
fi

if [ "$drv_class" = refactor ]; then
    TZ=UTC0 find "$run/work" -exec touch -h -t 200001010000 {} + || refuse "checkout-failed"
fi

if [ "$mode" = verify ] && [ "$plat" = linux ]; then
    python3 -I "$ROOT/scripts/evidence/opened-trace.py" "$run/work" "$run/opened.txt" "$$" > "$run/trace.out" 2>/dev/null &
    trace_pid=$!
    n=0
    until grep -qx READY "$run/trace.out" 2>/dev/null; do
        [ "$n" -lt 100 ] && kill -0 "$trace_pid" 2>/dev/null || refuse "trace-unavailable"
        sleep 0.1
        n=$((n + 1))
    done
fi

start_ms="$(now_ms)"
(
    ulimit -f 10240
    export SHELL=/bin/bash
    if [ "$plat" = darwin ]; then
        cd "$run/work" || exit 97
        "$TIMEOUT" --kill-after=10 "${EVIDENCE_TIMEOUT:-300}" \
            "$PYTHON" -I "$ROOT/scripts/evidence/pty-record.py" --log-out "$run/raw.log" --log-timing "$run/timing.log" --size "${cols}x${rows}" -- "${rec_cmd[@]}" \
            </dev/null >/dev/null 2>"$run/script.err"
    else
        "${wrap[@]+"${wrap[@]}"}" "$TIMEOUT" --kill-after=10 "${EVIDENCE_TIMEOUT:-300}" \
            "$SCRIPT" -q -e -E never --log-out "$run/raw.log" --log-timing "$run/timing.log" -c "$cmd_str" \
            </dev/null >/dev/null 2>"$run/script.err"
    fi
)
drv_rc=$?
duration_ms=$(($(now_ms) - start_ms))
trace_rc=0
if [ -n "$trace_pid" ]; then
    kill -TERM "$trace_pid" 2>/dev/null
    wait "$trace_pid" || trace_rc=$?
    trace_pid=""
fi

case "$drv_rc" in 124|137) refuse "timeout" 1 ;; esac
raw_size=0
[ -f "$run/raw.log" ] && raw_size="$(wc -c < "$run/raw.log")"
if [ "$drv_rc" -eq 153 ] || [ "$raw_size" -ge 10485760 ]; then refuse "output-cap" 1; fi
if [ -s "$run/script.err" ] || [ ! -f "$run/raw.log" ] || [ ! -f "$run/timing.log" ]; then
    refuse "script-error $(wc -c < "$run/script.err" 2>/dev/null || echo 0)"
fi
if [ "$mode" = verify ] && [ "$plat" = linux ]; then
    [ "$trace_rc" -eq 0 ] && [ -f "$run/opened.txt" ] || refuse "trace-unavailable"
fi

ex_err="$(node "$ROOT/scripts/evidence/render.mjs" --raw "$run/raw.log" --timing "$run/timing.log" --extract-payload "$run/payload.txt" 2>&1 >/dev/null)" || relay "$ex_err" "scanner-error"
chmod 600 "$run/payload.txt"
sc_out="$(node "$ROOT/scripts/evidence/secret-scan.mjs" --raw "$run/payload.txt" 2>/dev/null)" && sc_rc=0 || sc_rc=$?
case "$sc_rc" in
    0) ;;
    1)
        sc_first=""
        while read -r sc_line; do
            [ -n "$sc_line" ] || continue
            [ -n "$sc_first" ] || sc_first="$sc_line"
            case "$sc_line" in high-entropy*) ;; *) sc_first="$sc_line"; break ;; esac
        done <<<"$sc_out"
        refuse "secret-in-raw-output ${sc_first%% *}:${sc_first##*:}" 1 ;;
    *) refuse "scanner-error" ;;
esac
gl_out="$(TMPDIR="$run/scratch" bash "$ROOT/scripts/handover/chief-kit/bucket-gitleaks.sh" --config "$ROOT/.gitleaks.toml" "$run/payload.txt" 2>/dev/null)" && gl_rc=0 || gl_rc=$?
case "$gl_rc" in
    0) ;;
    1) gl_rules="${gl_out#GITLEAKS FINDING }"; refuse "secret-in-raw-output gitleaks:${gl_rules%%,*}" 1 ;;
    *) refuse "scanner-error" ;;
esac
rm -f "$run/payload.txt"

scrubs=("/home/work=<repo>" "/home/evidence=~" "/run/evidence/driver.sh=<driver>") # leak-allow: home-path | env-literal-ok: fixed guest scrub map
if [ "$no_sandbox" -eq 1 ] || [ "$plat" = darwin ]; then
    scrubs+=("$run/work=<repo>" "$run/home=~" "$run/ev/driver.sh=<driver>")
    if [ "$plat" = darwin ]; then
        case "$run" in /private/*) ;; *) scrubs+=("/private$run/work=<repo>" "/private$run/home=~" "/private$run/ev/driver.sh=<driver>") ;; esac
    fi
fi
side_title="$(printf '%s' "$side" | awk '{ print toupper(substr($0, 1, 1)) substr($0, 2) }')"
rd_err="$(node "$ROOT/scripts/evidence/render.mjs" --raw "$run/raw.log" --timing "$run/timing.log" --size "$size" \
    --label "$side_title ${ref:0:12}" --claim "$claim_text" --scrub "${scrubs[@]}" --out "$run/render" 2>&1 >/dev/null)" || relay "$rd_err" "scanner-error"

last_line="$(awk 'NF { l = $0 } END { print l }' "$run/render/transcript.txt")"
claim=""
want_exit=0
case "$last_line" in
    "EVIDENCE-CLAIM holds") claim=holds; want_exit=0 ;;
    "EVIDENCE-CLAIM fails: "?*) claim="fails: ${last_line#EVIDENCE-CLAIM fails: }"; want_exit=1 ;;
esac
claim_kind="${claim%%:*}"
mismatch() {
    printf 'EVIDENCE-REFUSED claim-mismatch side=%s exit=%s\nrecord: claim line read: %s\n' "$side" "$drv_rc" "$last_line" >&2
    exit 1
}
if [ "$mode" = verify ]; then
    [ -n "$claim" ] || refuse "no-claim"
    [ "$claim_kind" = "$expect" ] || mismatch
    [ "$drv_rc" -eq "$want_exit" ] || refuse "exit-mismatch side=$side exit=$drv_rc"
    if [ "$side" = mutant ] && [ "$claim_kind" = fails ]; then
        crash="$(crash_line < "$run/raw.log")"
        for scrub in "${scrubs[@]}"; do
            scrub_to="${scrub#*=}"
            crash="${crash//"${scrub%%=*}"/$scrub_to}"
        done
        [ -z "$crash" ] || crash="$(printf '%s' "$crash" | node --input-type=module -e 'import { readFileSync } from "node:fs"; const { redact } = await import(process.argv[1]); process.stdout.write(redact(readFileSync(0, "utf8")));' "$ROOT/scripts/handover/chief-kit/redact.mjs" 2>/dev/null)" || crash="(its text cannot be shown)"
        [ -z "$crash" ] || refuse "mutant-crashed $mutated_at: ${crash:0:200}"
    fi
else
    want_claim=holds
    { [ "$mode" = pr ] && [ "$side" = before ] && [ "$drv_class" != refactor ]; } && want_claim=fails
    [ -n "$claim" ] && [ "$claim_kind" = "$want_claim" ] && [ "$drv_rc" -eq "$want_exit" ] || mismatch
fi

out_dirty=1
drop_out
mkdir -p "$out/frames" || refuse "scratch-unavailable"
cp "$run/render/transcript.txt" "$run/render/final.txt" "$out/" || refuse "scratch-unavailable"
cp "$run"/render/frames/*.txt "$out/frames/" || refuse "scratch-unavailable"
[ "$mode" != verify ] || [ "$plat" != linux ] || cp "$run/opened.txt" "$out/opened.txt" || refuse "scratch-unavailable"
hashes_before="$(node "$run/scratch/evh.mjs" hash "$out")" || refuse "scratch-unavailable"

stable=0
if [ "$no_media" -eq 0 ]; then
    BROWSER=""
    if [ -n "${EVIDENCE_CHROMIUM:-}" ]; then
        BROWSER="$(command -v "$EVIDENCE_CHROMIUM" 2>/dev/null)" || BROWSER=""
    else
        for b in chromium chromium-browser google-chrome; do
            BROWSER="$(command -v "$b" 2>/dev/null)" && break
            BROWSER=""
        done
        if [ -z "$BROWSER" ]; then
            for b in "${PLAYWRIGHT_BROWSERS_PATH:-${HOME:-/nonexistent}/.cache/ms-playwright}"/chromium_headless_shell-*/chrome-linux*/headless_shell; do
                [ -x "$b" ] && BROWSER="$b"
            done
        fi
    fi
    [ -n "$BROWSER" ] || refuse "tool-missing chromium"
    (umask 077 && mkdir "$run/chrome" "$run/chrome-home") || refuse "scratch-unavailable"
    shot_slot() {
        env -i PATH=/usr/bin:/bin HOME="$3-home" "$BROWSER" --headless --incognito --disable-extensions \
            --disable-background-networking --no-first-run --disable-gpu --hide-scrollbars --user-data-dir="$3" \
            "--host-resolver-rules=MAP * ~NOTFOUND" --window-size=1920,1080 --screenshot="$1" "file://$2" </dev/null >/dev/null 2>&1
        [ -s "$1" ]
    }
    shot() {
        shot_slot "$1" "$2" "$run/chrome" || refuse "media-failed"
    }
    shot_wait() {
        local sp shot_bad=0
        for sp in ${shot_pids[@]+"${shot_pids[@]}"}; do wait "$sp" || shot_bad=1; done
        shot_pids=()
        [ "$shot_bad" -eq 0 ] || refuse "media-failed"
    }
    chrome_jobs="${EVIDENCE_CHROMIUM_JOBS:-4}"
    case "$chrome_jobs" in ""|*[!0-9]*|0) chrome_jobs=1 ;; esac
    shot "$run/cap1.png" "$run/render/final.html"
    sleep 0.5
    shot "$run/cap2.png" "$run/render/final.html"
    cmp -s "$run/cap1.png" "$run/cap2.png" || refuse "unstable-still" 1
    stable=1
    last_html="$(find "$run/render/frames" -name '*.html' | sort | tail -n 1)"
    slot=0
    for h in "$run"/render/frames/*.html; do
        if [ "$h" = "$last_html" ]; then
            cp "$run/cap1.png" "${h%.html}.png"
            continue
        fi
        prof="$run/chrome"
        if [ "$slot" -gt 0 ]; then
            prof="$run/chrome-s$slot"
            [ -d "$prof" ] || (umask 077 && mkdir "$prof" "$prof-home") || refuse "scratch-unavailable"
        fi
        shot_slot "${h%.html}.png" "$h" "$prof" &
        shot_pids+=("$!")
        slot=$((slot + 1))
        if [ "$slot" -ge "$chrome_jobs" ]; then
            shot_wait
            slot=0
        fi
    done
    shot_wait
    "$FFMPEG" -y -v error -nostdin -f concat -safe 0 -i "$run/render/frames.ffconcat" -c:v libx264 -pix_fmt yuv420p -r 8 \
        -map_metadata -1 -metadata:s:v:0 encoder= -fflags +bitexact -flags:v +bitexact -bsf:v filter_units=remove_types=6 \
        -movflags +faststart "$run/raw.mp4" </dev/null >/dev/null 2>&1 || refuse "media-failed"
    "$FFMPEG" -y -v error -nostdin -i "$run/raw.mp4" -c copy -map_metadata -1 -map_metadata:s:v -1 -metadata:s:v:0 encoder= \
        -fflags +bitexact -movflags +faststart "$out/recording.mp4" </dev/null >/dev/null 2>&1 || refuse "media-failed"
    rm -f "$run/raw.mp4"
    cp "$run/cap1.png" "$out/screenshot.png" || refuse "scratch-unavailable"
    hashes_after="$(node "$run/scratch/evh.mjs" hash "$out" 2>/dev/null)" || hashes_after=""
    [ "$hashes_before" = "$hashes_after" ] || refuse "hash-mismatch" 1
fi

node "$run/scratch/evh.mjs" side "$out" "mode=$mode" "side=$side" "recorded_at=$(date -u +%Y-%m-%dT%H:%M:%SZ)" "ref=$ref" \
    "driver_path=$driver_path" "driver_blob=$driver_blob" "driver_file=$run/ev/driver.sh" "exit=$drv_rc" "claim=$claim" \
    "duration_ms=$duration_ms" "size=$size" "sandbox=$sandbox" "toolchain=$toolchain" "test=$test_flag" "stable=$stable" "tools=$tools" "recorded_on=$recorded_on" "pr_data_sha256=$pr_data_sha256" "boat_number=$boat_number" "mutate=$mutate" \
    "platform=$plat" "trace=$([ "$plat" = darwin ] && [ "$mode" = verify ] && [ "$DARWIN_TRACE" = none ] && printf '%s' deferred-linux)" || refuse "scratch-unavailable"
printf 'EVIDENCE-RECORDED side=%s claim=%s\n' "$side" "$claim_kind"
