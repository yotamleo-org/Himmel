#!/usr/bin/env bash
# record.sh - records one side of a PR evidence pair from one committed driver (D2).
#   record.sh --mode pr|proof --ticket <KEY> --side before|after --ref <sha> --driver-ref <sha> --pr <N> --slug <owner/name> --out <dir> [--no-media] [--no-sandbox] [--test-gh <dir>] [--pin-ref <ref>]
# shellcheck disable=SC2015
set -uo pipefail

DRIVERS=scripts/evidence/drivers

refuse() { printf 'EVIDENCE-REFUSED %s\n' "$1" >&2; exit "${2:-2}"; }
usage() { printf 'usage: record.sh --mode pr|proof --ticket <KEY> --side before|after --ref <sha> --driver-ref <sha> --pr <N> --slug <owner/name> --out <dir> [--no-media] [--no-sandbox] [--test-gh <dir>] [--pin-ref <ref>]\n' >&2; exit 2; }

[ "$(uname -s)" = Linux ] || refuse "platform: Linux only"

mode="" ticket="" side="" ref="" driver_ref="" pr="" slug="" out="" test_gh="" pin_ref=""
no_media=0 no_sandbox=0
while [ $# -gt 0 ]; do
    case "$1" in
        --mode) [ $# -ge 2 ] || usage; mode="$2"; shift 2 ;;
        --ticket) [ $# -ge 2 ] || usage; ticket="$2"; shift 2 ;;
        --side) [ $# -ge 2 ] || usage; side="$2"; shift 2 ;;
        --ref) [ $# -ge 2 ] || usage; ref="$2"; shift 2 ;;
        --driver-ref) [ $# -ge 2 ] || usage; driver_ref="$2"; shift 2 ;;
        --pr) [ $# -ge 2 ] || usage; pr="$2"; shift 2 ;;
        --slug) [ $# -ge 2 ] || usage; slug="$2"; shift 2 ;;
        --out) [ $# -ge 2 ] || usage; out="$2"; shift 2 ;;
        --test-gh) [ $# -ge 2 ] || usage; test_gh="$2"; shift 2 ;;
        --pin-ref) [ $# -ge 2 ] || usage; pin_ref="$2"; shift 2 ;;
        --no-media) no_media=1; shift ;;
        --no-sandbox) no_sandbox=1; shift ;;
        *) usage ;;
    esac
done
case "$mode" in pr|proof) ;; *) usage ;; esac
case "$side" in before|after) ;; *) usage ;; esac
[[ $ticket =~ ^[A-Z][A-Z0-9]*-[0-9]+$ ]] || usage
[[ $ref =~ ^[0-9a-f]{40}$ ]] || usage
[[ $driver_ref =~ ^[0-9a-f]{40}$ ]] || usage
[[ $pr =~ ^[0-9]+$ ]] || usage
[[ $slug =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] || usage
[ -n "$out" ] || usage
[ -z "$pin_ref" ] || [[ $pin_ref =~ ^[A-Za-z0-9._/@^~-]+$ ]] || usage
if [ "$mode" = proof ]; then
    [ "$side" = after ] && [ "$no_media" -eq 1 ] || usage
fi
if [ -n "$test_gh" ]; then
    [[ $slug =~ ^fixture-[A-Za-z0-9._-]+/fixture-[A-Za-z0-9._-]+$ ]] || refuse "invalid-test-gh"
    [[ $ticket =~ ^TEST-[0-9]+$ ]] || refuse "invalid-test-gh"
fi
case "$out" in /*) ;; *) out="$PWD/$out" ;; esac

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(git -C "$HERE" rev-parse --show-toplevel 2>/dev/null)" || ROOT=""
[ -n "$ROOT" ] || refuse "toolchain-not-main scripts/evidence/record.sh"

default_pin=refs/remotes/origin/main
pin="${pin_ref:-$default_pin}"
git -C "$ROOT" rev-parse -q --verify "$pin^{commit}" >/dev/null 2>&1 || refuse "toolchain-not-main $pin"
pin_commit="$(git -C "$ROOT" rev-parse "$pin^{commit}")"
for p in scripts/evidence/record.sh scripts/evidence/render.mjs scripts/evidence/secret-scan.mjs scripts/evidence/gate.sh \
    scripts/evidence/compose.mjs scripts/evidence/publish.sh scripts/evidence/prove.sh \
    scripts/handover/chief-kit/redact.mjs scripts/handover/chief-kit/bucket-gitleaks.sh scripts/guardrails/leak-classes.sh \
    scripts/lib/session-lane.sh scripts/lib/himmel-tmp.sh .gitleaks.toml; do
    here_has=0
    [ -e "$ROOT/$p" ] && here_has=1
    pin_blob="$(git -C "$ROOT" rev-parse -q --verify "$pin_commit:$p" 2>/dev/null)" || pin_blob=""
    [ "$here_has" -eq 0 ] && [ -z "$pin_blob" ] && continue
    [ "$here_has" -eq 1 ] && [ -n "$pin_blob" ] || refuse "toolchain-not-main $p"
    [ "$(git -C "$ROOT" hash-object --no-filters -- "$ROOT/$p" 2>/dev/null)" = "$pin_blob" ] || refuse "toolchain-not-main $p"
done
if [ -n "$pin_ref" ] && [ "$pin_ref" != "$default_pin" ]; then toolchain="test"; else toolchain="main@$pin_commit"; fi
test_flag=false
{ [ -n "$test_gh" ] || [ "$no_sandbox" -eq 1 ] || [ -n "$pin_ref" ]; } && test_flag=true

sys_tool() {
    local d
    for d in /usr/bin /bin; do
        [ -x "$d/$1" ] && { printf '%s\n' "$d/$1"; return 0; }
    done
    return 1
}
for t in node gitleaks git; do command -v "$t" >/dev/null 2>&1 || refuse "tool-missing $t"; done
TIMEOUT="$(sys_tool timeout)" || refuse "tool-missing timeout"
SCRIPT="$(sys_tool script)" || refuse "tool-missing script"
script_help="$("$SCRIPT" --help 2>&1)"
case "$script_help" in *log-timing*) ;; *) refuse "tool-missing script" ;; esac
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
    bad_entries="$(find "$real_dir" \( -type l -o \( -type f -perm /111 \) -o \( ! -type d ! -type f \) \) 2>/dev/null)" || refuse "invalid-test-gh"
    [ -z "$bad_entries" ] || refuse "invalid-test-gh"
fi

# shellcheck source=../lib/himmel-tmp.sh
. "$ROOT/scripts/lib/himmel-tmp.sh"
run="" out_dirty=0
drop_out() {
    rm -rf -- "$out/frames" "$out/final.txt" "$out/transcript.txt" "$out/screenshot.png" "$out/recording.mp4" "$out/side.json"
}
cleanup() {
    local rc=$?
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
        process.stdout.write(`${[f(j.state), j.isCrossRepository === true ? 'true' : 'false', f(j.baseRefOid), f(j.headRefOid), f(j.mergeCommit && j.mergeCommit.oid)].join('\n')}\n`);
    } catch { process.exit(1); }
});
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
        files: { 'transcript.txt': fileHash('transcript.txt'), 'screenshot.png': fileHash('screenshot.png'), 'recording.mp4': fileHash('recording.mp4') },
    };
    writeFileSync(join(out, 'side.json'), `${JSON.stringify(side, null, 2)}\n`);
}
JS

if [ "$no_sandbox" -eq 0 ]; then
    if [ -n "$test_gh" ]; then
        pr_json="$(env -i HOME="$run/home" PATH="$PATH" node "$run/scratch/gh-read.mjs" "$real_dir" "$pr" "$slug" 2>/dev/null)" || refuse "pr-metadata-unavailable"
    else
        GH_BIN=""
        for g in /usr/bin/gh /usr/local/bin/gh /bin/gh; do
            [ -x "$g" ] && { GH_BIN="$g"; break; }
        done
        [ -n "$GH_BIN" ] || refuse "tool-missing gh"
        pr_json="$("$GH_BIN" pr view "$pr" --repo "$slug" --json state,isCrossRepository,baseRefOid,headRefOid,mergeCommit 2>/dev/null)" || refuse "pr-metadata-unavailable"
    fi
    pr_fields="$(printf '%s' "$pr_json" | node "$run/scratch/pr-fields.mjs" 2>/dev/null)" || refuse "pr-metadata-unavailable"
    { IFS= read -r pr_state; IFS= read -r pr_cross; IFS= read -r pr_base; IFS= read -r pr_head; IFS= read -r pr_merge; } <<<"$pr_fields"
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
    1) sc_first="${sc_out%%$'\n'*}"; refuse "${sc_first//"$run/ev/driver.sh"/$driver_path}" 1 ;;
    *) refuse "scanner-error" ;;
esac
claim_text="$(sed -n 's/^# evidence:[[:space:]]*//p' "$run/ev/driver.sh" | head -n 1)"
size="$(sed -n 's/^# size:[[:space:]]*\([0-9][0-9]*x[0-9][0-9]*\)[[:space:]]*$/\1/p' "$run/ev/driver.sh" | head -n 1)"
size="${size:-160x45}"
cols="${size%x*}" rows="${size#*x}"

git -C "$ROOT" archive --format=tar "$ref" 2>/dev/null | tar -x -C "$run/work" 2>/dev/null || refuse "checkout-failed"

if [ "$no_sandbox" -eq 0 ]; then
    SYSTEMD_RUN="$(sys_tool systemd-run)" || refuse "no-sandbox-available"
    BWRAP="$(sys_tool bwrap)" || refuse "no-sandbox-available"
    "$BWRAP" --ro-bind / / true >/dev/null 2>&1 || refuse "no-sandbox-available"
    "$SYSTEMD_RUN" --user --scope --quiet true >/dev/null 2>&1 || refuse "no-sandbox-available"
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
    bwrap_args+=(
        --bind "$run/work" /home/work --bind "$run/home" /home/evidence --ro-bind "$run/ev" /run/evidence # leak-allow: home-path | env-literal-ok: fixed guest mount points
        --bind "$run/tmp" /tmp
        --chdir /home/work --unshare-net --unshare-pid --unshare-ipc --unshare-uts --hostname evidence # leak-allow: home-path | env-literal-ok: fixed guest mount point
        --die-with-parent --new-session --clearenv
        --setenv PATH /usr/local/bin:/usr/bin:/bin --setenv LANG C.UTF-8 --setenv TERM xterm-256color
        --setenv COLUMNS "$cols" --setenv LINES "$rows" --setenv HOME /home/evidence --setenv USER evidence --setenv LOGNAME evidence # leak-allow: home-path | env-literal-ok: fixed guest home
        --setenv TMPDIR /tmp
        --setenv EVIDENCE_SIDE "$side" --setenv EVIDENCE_REPO /home/work # leak-allow: home-path | env-literal-ok: fixed guest mount point
    )
    inner="stty cols $cols rows $rows; exec bash /run/evidence/driver.sh"
    cmd_str="$(printf '%q ' "$BWRAP" "${bwrap_args[@]}")bash -c $(printf '%q' "$inner")"
    wrap=("$SYSTEMD_RUN" --user --scope --quiet -p TasksMax=512 -p MemoryMax=4G --)
    sandbox=bwrap
else
    inner="cd $(printf '%q' "$run/work") && stty cols $cols rows $rows; exec bash $(printf '%q' "$run/ev/driver.sh")"
    cmd_str="$(printf '%q ' /usr/bin/env -i "HOME=$run/home" "TMPDIR=$run/tmp" PATH=/usr/local/bin:/usr/bin:/bin LANG=C.UTF-8 TERM=xterm-256color \
        "COLUMNS=$cols" "LINES=$rows" USER=evidence LOGNAME=evidence "EVIDENCE_SIDE=$side" "EVIDENCE_REPO=$run/work" /bin/bash)-c $(printf '%q' "$inner")"
    wrap=()
    sandbox=none
fi

start_ms="$(date +%s%3N)"
(
    ulimit -f 10240
    export SHELL=/bin/bash
    "${wrap[@]+"${wrap[@]}"}" "$TIMEOUT" --kill-after=10 "${EVIDENCE_TIMEOUT:-300}" \
        "$SCRIPT" -q -e -E never --log-out "$run/raw.log" --log-timing "$run/timing.log" -c "$cmd_str" \
        </dev/null >/dev/null 2>"$run/script.err"
)
drv_rc=$?
duration_ms=$(($(date +%s%3N) - start_ms))

case "$drv_rc" in 124|137) refuse "timeout" 1 ;; esac
raw_size=0
[ -f "$run/raw.log" ] && raw_size="$(wc -c < "$run/raw.log")"
if [ "$drv_rc" -eq 153 ] || [ "$raw_size" -ge 10485760 ]; then refuse "output-cap" 1; fi
if [ -s "$run/script.err" ] || [ ! -f "$run/raw.log" ] || [ ! -f "$run/timing.log" ]; then
    refuse "script-error $(wc -c < "$run/script.err" 2>/dev/null || echo 0)"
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
if [ "$no_sandbox" -eq 1 ]; then scrubs+=("$run/work=<repo>" "$run/home=~" "$run/ev/driver.sh=<driver>"); fi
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
want_claim=holds
{ [ "$mode" = pr ] && [ "$side" = before ]; } && want_claim=fails
claim_kind="${claim%%:*}"
[ -n "$claim" ] && [ "$claim_kind" = "$want_claim" ] && [ "$drv_rc" -eq "$want_exit" ] || refuse "claim-mismatch side=$side exit=$drv_rc" 1

out_dirty=1
drop_out
mkdir -p "$out/frames" || refuse "scratch-unavailable"
cp "$run/render/transcript.txt" "$run/render/final.txt" "$out/" || refuse "scratch-unavailable"
cp "$run"/render/frames/*.txt "$out/frames/" || refuse "scratch-unavailable"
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
    shot() {
        env -i PATH=/usr/bin:/bin HOME="$run/chrome-home" "$BROWSER" --headless --incognito --disable-extensions \
            --disable-background-networking --no-first-run --disable-gpu --hide-scrollbars --user-data-dir="$run/chrome" \
            "--host-resolver-rules=MAP * ~NOTFOUND" --window-size=1920,1080 --screenshot="$1" "file://$2" </dev/null >/dev/null 2>&1
        [ -s "$1" ] || refuse "media-failed"
    }
    shot "$run/cap1.png" "$run/render/final.html"
    sleep 0.5
    shot "$run/cap2.png" "$run/render/final.html"
    cmp -s "$run/cap1.png" "$run/cap2.png" || refuse "unstable-still" 1
    stable=1
    last_html="$(find "$run/render/frames" -name '*.html' | sort | tail -n 1)"
    for h in "$run"/render/frames/*.html; do
        if [ "$h" = "$last_html" ]; then cp "$run/cap1.png" "${h%.html}.png"; else shot "${h%.html}.png" "$h"; fi
    done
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
    "duration_ms=$duration_ms" "size=$size" "sandbox=$sandbox" "toolchain=$toolchain" "test=$test_flag" "stable=$stable" || refuse "scratch-unavailable"
printf 'EVIDENCE-RECORDED side=%s claim=%s\n' "$side" "$claim_kind"
