#!/usr/bin/env bash
# t1.sh — run one real check inside bwrap against HEAD (twice) and against the merge-base, write the T1 artifact.
# Platform guard (linux-only): needs unprivileged bwrap with user namespaces.
# Usage: t1.sh --ticket HIMMEL-N --base <ref> [--class C] [--share-net] [--allow-stderr] [--with-cred NAME] [--entrypoint P] (--check-file P | -- <cmd...>)
set -uo pipefail

usage() {
    echo "usage: t1.sh --ticket HIMMEL-N --base <ref> [--class fix|feature|refactor|perf] [--share-net] [--allow-stderr]" >&2
    echo "             [--with-cred NAME]... [--entrypoint <path>] (--check-file <path> | -- <cmd...>)" >&2
    exit 2
}
die() { echo "t1: $1" >&2; exit 2; }

ticket="" base_ref="" class="fix" share_net=false allow_stderr=false entrypoint="" check_file=""
creds=()
while [ $# -gt 0 ]; do
    case "$1" in
        --ticket) [ $# -ge 2 ] || usage; ticket="$2"; shift 2 ;;
        --base) [ $# -ge 2 ] || usage; base_ref="$2"; shift 2 ;;
        --class) [ $# -ge 2 ] || usage; class="$2"; shift 2 ;;
        --entrypoint) [ $# -ge 2 ] || usage; entrypoint="$2"; shift 2 ;;
        --check-file) [ $# -ge 2 ] || usage; check_file="$2"; shift 2 ;;
        --with-cred) [ $# -ge 2 ] || usage; creds+=("$2"); shift 2 ;;
        --share-net) share_net=true; shift ;;
        --allow-stderr) allow_stderr=true; shift ;;
        --) shift; break ;;
        *) usage ;;
    esac
done
[ -n "$ticket" ] && [ -n "$base_ref" ] || usage
case "$ticket" in [A-Z]*-[0-9]*) ;; *) die "--ticket must look like HIMMEL-N, got '$ticket'" ;; esac
case "$class" in fix|feature|refactor|perf) ;; *) die "--class must be fix, feature, refactor or perf, got '$class'" ;; esac
for c in ${creds[@]+"${creds[@]}"}; do
    case "$c" in [A-Z]*) ;; *) die "--with-cred takes an environment variable name, got '$c'" ;; esac
    case "$c" in *[!A-Z0-9_]*) die "--with-cred takes an environment variable name, got '$c'" ;; esac
    [ -n "${!c:-}" ] || die "--with-cred $c: the variable is not set in this shell"
done
if [ -n "$check_file" ]; then
    [ $# -eq 0 ] || die "--check-file and -- <cmd> are mutually exclusive"
    cmd=(bash "$check_file")
else
    [ $# -gt 0 ] || usage
    cmd=("$@")
fi

[ "$(uname -s)" = Linux ] || die "T1 needs Linux bwrap; this is $(uname -s). Run the check on a Linux host or lease a T3 clean-room VM instead; there is no unsandboxed fallback"
for tool in bwrap git jq sha256sum; do
    command -v "$tool" >/dev/null 2>&1 || die "$tool not found on PATH (install bubblewrap); there is no unsandboxed fallback"
done
bwrap --unshare-user --ro-bind / / true 2>/dev/null || die "bwrap cannot create an unprivileged user namespace here (on Ubuntu 24.04 AppArmor restricts it: kernel.apparmor_restrict_unprivileged_userns); there is no unsandboxed fallback"

wt=$(git rev-parse --show-toplevel 2>/dev/null) || die "not inside a git worktree"
head_sha=$(git -C "$wt" rev-parse --verify "HEAD^{commit}" 2>/dev/null) || die "cannot resolve HEAD"
base_sha=$(git -C "$wt" rev-parse --verify "$base_ref^{commit}" 2>/dev/null) || die "cannot resolve --base '$base_ref'"
merge_base=$(git -C "$wt" merge-base "$base_sha" "$head_sha" 2>/dev/null) || die "HEAD and $base_ref share no history"
gitdir=$(git -C "$wt" rev-parse --absolute-git-dir)
common=$(git -C "$wt" rev-parse --path-format=absolute --git-common-dir)
primary_root=""
[ "$(basename "$common")" != .git ] || primary_root=$(dirname "$common")
head_dirty=false
[ -z "$(git -C "$wt" status --porcelain 2>/dev/null)" ] || head_dirty=true

check_blob="" check_rel=""
if [ -n "$check_file" ]; then
    check_rel=$(git -C "$wt" ls-files --full-name -- "$check_file")
    [ -n "$check_rel" ] || die "--check-file $check_file is not a file tracked by git in this worktree"
    git -C "$wt" diff --quiet HEAD -- "$check_rel" || die "--check-file $check_rel differs from HEAD: commit the reviewed check before running it"
    check_blob=$(git -C "$wt" rev-parse "HEAD:$check_rel")
    cmd=(bash "$check_rel")
fi
harness_blob=$(git hash-object "${BASH_SOURCE[0]}")
[ -n "$entrypoint" ] || entrypoint="${check_rel:-${cmd[0]}}"

tmp_parent="${TMPDIR:-$HOME/himmel_tmp}"
mkdir -p "$tmp_parent" || die "cannot create $tmp_parent"
root="$tmp_parent/verify-t1-$$.$RANDOM$RANDOM"
mkdir -m 700 "$root" || die "cannot create the sandbox directory $root"
base_wt="$root/base-tree"
# shellcheck disable=SC2329  # runs from the EXIT trap
cleanup() {
    git -C "$wt" worktree remove --force "$base_wt" >/dev/null 2>&1
    git -C "$wt" worktree prune >/dev/null 2>&1
    rm -rf "$root"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

git -C "$wt" worktree add --detach "$base_wt" "$merge_base" >/dev/null 2>&1 || die "cannot create a worktree of $merge_base"

sed_escape() { printf '%s' "$1" | sed 's/[][\.*^$|/]/\\&/g'; }

run_leg() {
    local leg="$1" tree="$2" t0 t1
    local home="$root/$leg-home" uid
    uid=$(id -u)
    mkdir -p "$home/.tmp"
    local args=(--die-with-parent --unshare-user --unshare-pid --unshare-ipc)
    $share_net || args+=(--unshare-net)
    args+=(--ro-bind / / --dev /dev --proc /proc --tmpfs /run --tmpfs "/run/user/$uid")
    ! $share_net || args+=(--ro-bind-try /run/systemd/resolve /run/systemd/resolve)
    args+=(--bind "$home" "$HOME")
    local dir
    for dir in .bun .local/bin .local/share/claude .t3/bin; do args+=(--ro-bind-try "$HOME/$dir" "$HOME/$dir"); done
    args+=(--tmpfs "$(printf '/%s' tmp)" --bind "$tree" "$tree")
    [ -z "$check_rel" ] || [ "$tree" = "$wt" ] || args+=(--ro-bind "$wt/$check_rel" "$tree/$check_rel")
    local entry
    for entry in "$tree"/.env*; do [ ! -e "$entry" ] || args+=(--ro-bind /dev/null "$entry"); done
    if [ -n "$primary_root" ] && [ "$primary_root" != "$tree" ]; then
        case "$tree" in "$primary_root"/*) ;; *)
            args+=(--tmpfs "$primary_root")
            for entry in "$tree"/* "$tree"/.[!.]*; do
                case "${entry##*/}" in .git|.env*) continue ;; esac
                [ ! -e "$entry" ] || args+=(--ro-bind "$entry" "$primary_root/${entry##*/}")
            done ;;
        esac
    fi
    args+=(--ro-bind "$common" "$common" --ro-bind "$gitdir" "$gitdir" --chdir "$tree" --clearenv
        --setenv PATH "$PATH" --setenv HOME "$HOME" --setenv TMPDIR "$HOME/.tmp" --setenv USER "${USER:-user}"
        --setenv LANG "${LANG:-C}" --setenv TERM "${TERM:-dumb}" --setenv HIMMEL_VERIFY_T1 1 --setenv HIMMEL_SECRETS_KEYRING off)
    local c
    for c in ${creds[@]+"${creds[@]}"}; do args+=(--setenv "$c" "${!c}"); done
    t0=$(date +%s%N)
    bwrap "${args[@]}" "${cmd[@]}" >"$root/$leg.out.raw" 2>"$root/$leg.err.raw" </dev/null
    echo $? >"$root/$leg.rc"
    t1=$(date +%s%N)
    echo $(( (t1 - t0) / 1000000 )) >"$root/$leg.ms"
    sed -e "s|$(sed_escape "$tree")|<WT>|g" -e "s|$(sed_escape "$root")|<SANDBOX>|g" "$root/$leg.out.raw" >"$root/$leg.out"
    sed -e "s|$(sed_escape "$tree")|<WT>|g" -e "s|$(sed_escape "$root")|<SANDBOX>|g" "$root/$leg.err.raw" >"$root/$leg.err"
}

started=$(date -u +%Y-%m-%dT%H:%M:%SZ)
run_leg head "$wt"
run_leg head2 "$wt"
run_leg base "$base_wt"
ended=$(date -u +%Y-%m-%dT%H:%M:%SZ)

for leg in head head2 base; do
    for sha in "$head_sha" "$base_sha" "$merge_base"; do
        if grep -qF -e "$sha" -e "${sha:0:12}" "$root/$leg.out" "$root/$leg.err"; then
            echo "t1: FAIL the $leg observable embeds a commit SHA (${sha:0:12}); an observable that names the commit it ran on can never match across HEAD and base" >&2
            exit 1
        fi
    done
done

observable() {
    local leg="$1"
    jq -n \
        --arg out_sha "$(sha256sum <"$root/$leg.out" | cut -d' ' -f1)" \
        --arg err_sha "$(sha256sum <"$root/$leg.err" | cut -d' ' -f1)" \
        --arg out_ex "$(head -c 400 "$root/$leg.out")" \
        --arg err_ex "$(head -c 400 "$root/$leg.err")" \
        --argjson err_lines "$(wc -l <"$root/$leg.err")" \
        '{stdout_sha256: $out_sha, stderr_sha256: $err_sha, stdout_excerpt: $out_ex, stderr_excerpt: $err_ex, stderr_lines: $err_lines}'
}

rc_head=$(<"$root/head.rc") rc_base=$(<"$root/base.rc") rc_head2=$(<"$root/head2.rc")
obs_head=$(observable head) obs_head2=$(observable head2) obs_base=$(observable base)
hashes() { jq -c '{stdout_sha256, stderr_sha256}' <<<"$1"; }
deterministic=false
[ "$rc_head" = "$rc_head2" ] && [ "$(hashes "$obs_head")" = "$(hashes "$obs_head2")" ] && deterministic=true
identical=false
[ "$rc_head" = "$rc_base" ] && [ "$(hashes "$obs_head")" = "$(hashes "$obs_base")" ] && identical=true

outdir="${HIMMEL_VERIFY_DIR:-$HOME/.himmel/verify}/$head_sha"
mkdir -p "$outdir" || die "cannot create $outdir"
net=none
! $share_net || net=host
jq -n \
    --arg ticket "$ticket" --arg class "$class" --argjson cmd "$(printf '%s\n' "${cmd[@]}" | jq -R . | jq -s .)" \
    --arg entrypoint "$entrypoint" --arg check_path "$check_rel" --arg check_blob "$check_blob" --arg harness_blob "$harness_blob" \
    --arg head "$head_sha" --arg base "$base_sha" --arg merge_base "$merge_base" --argjson head_dirty "$head_dirty" \
    --argjson rc_head "$rc_head" --argjson rc_base "$rc_base" \
    --argjson obs_head "$obs_head" --argjson obs_base "$obs_base" --argjson deterministic "$deterministic" \
    --argjson creds "$(printf '%s\n' ${creds[@]+"${creds[@]}"} | jq -R 'select(length > 0)' | jq -s .)" --arg net "$net" \
    --arg started "$started" --arg ended "$ended" \
    --argjson ms_head "$(<"$root/head.ms")" --argjson ms_base "$(<"$root/base.ms")" \
    '{schema: 1, tier: "T1", class: $class, check_path: (if $check_path == "" then null else $check_path end),
      check_blob: (if $check_blob == "" then null else $check_blob end), harness_blob: $harness_blob,
      head: $head, base: $base, merge_base: $merge_base, rc_base: $rc_base, rc_head: $rc_head,
      observable_base: $obs_base, observable_head: $obs_head, deterministic: $deterministic, creds: $creds,
      net: $net, started: $started, ended: $ended, cost_usd: 0,
      ticket: $ticket, cmd: $cmd, entrypoint: $entrypoint, head_dirty: $head_dirty, wall_ms_head: $ms_head, wall_ms_base: $ms_base}' \
    >"$outdir/t1.json.tmp" || die "cannot write $outdir/t1.json"
mv "$outdir/t1.json.tmp" "$outdir/t1.json" || die "cannot write $outdir/t1.json"

echo "t1: $ticket class=$class rc_head=$rc_head rc_base=$rc_base deterministic=$deterministic identical=$identical -> $outdir/t1.json"

fail() { echo "t1: FAIL $1" >&2; verdict=1; }
verdict=0
[ "$rc_head" -eq 0 ] || fail "head exited $rc_head: $(head -c 300 "$root/head.err")"
$deterministic || fail "head is not deterministic: two runs of the same command observed different output or exit codes"
if ! $allow_stderr && [ -s "$root/head.err" ]; then
    fail "head wrote to stderr (pass --allow-stderr only when that is the contract): $(head -c 300 "$root/head.err")"
fi
case "$class" in
    fix) [ "$rc_base" -ne 0 ] || fail "class fix needs the base to fail (RED control); the base exited 0" ;;
    feature) ! $identical || fail "class feature needs the base to observe something different; the base and head are identical" ;;
    refactor|perf) $identical || fail "class $class needs identical base and head observables; they differ" ;;
esac
exit "$verdict"
