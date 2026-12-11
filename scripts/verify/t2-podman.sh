#!/usr/bin/env bash
# standalone-cli: chief — run T2 container verification of a PR head before merge
# Platform guard: Linux-only (GNU date, comm, tar and sha256sum).
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)" || exit 2
harness_root="$(git -C "$here" rev-parse --show-toplevel 2>/dev/null)" || { echo "t2-podman: not in a git work tree" >&2; exit 2; }
# shellcheck source=../lib/himmel-tmp.sh
. "$harness_root/scripts/lib/himmel-tmp.sh" || exit 2
# shellcheck source=../lib/vm-guest-excludes.sh
. "$harness_root/scripts/lib/vm-guest-excludes.sh" || exit 2

usage() {
    cat <<'EOF'
Usage: t2-podman.sh [--distro arch|ubuntu|both] [--ticket HIMMEL-NNNN] [--cmd "<cmd>"]
                    [--rebuild] [--dirty] [--src <repo>]

Runs setup.sh, himmel-doctor.sh --json (0 FAIL) and uninstall.sh --yes --skip-plugins
(rc 0) inside rootless Podman, --network none, on Arch and Ubuntu concurrently.
Linux hosts only.

  --cmd      run this instead, in a writable copy of the tree at /work/himmel
  --rebuild  rebuild the image (otherwise cached under a tag keyed by the sha256 of
             the Containerfile and the Jira/Bitbucket lockfiles)
  --dirty    stage the working tree (tracked + untracked, secrets excluded), not HEAD
  --src      repo to verify (default: this checkout)

The checkout is never mounted: a staged copy is scanned for .env* and *.local.json,
refused on any hit, then mounted :ro at /src.
Artifact: ${HIMMEL_VERIFY_DIR:-~/.himmel/verify}/<head>/t2-<distro>.json
(-dirty and -custom are appended for --dirty and --cmd runs, so they never replace it)
Exit: 0 every leg passed, 1 a leg failed, 2 refused or usage.
EOF
}

die() { echo "t2-podman: $1" >&2; exit 2; }
now_ms() { date +%s%3N; }
iso_now() { date -u +%Y-%m-%dT%H:%M:%S.%3NZ; }

distro=both ticket="" cmd="" rebuild=0 dirty=0 src="$harness_root"
while [ $# -gt 0 ]; do
    case "$1" in
        --distro) [ $# -ge 2 ] || die "--distro needs a value"; distro="$2"; shift 2 ;;
        --ticket) [ $# -ge 2 ] || die "--ticket needs a value"; ticket="$2"; shift 2 ;;
        --cmd)    [ $# -ge 2 ] || die "--cmd needs a value"; cmd="$2"; shift 2 ;;
        --src)    [ $# -ge 2 ] || die "--src needs a value"; src="$2"; shift 2 ;;
        --rebuild) rebuild=1; shift ;;
        --dirty)  dirty=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; die "unknown argument: $1" ;;
    esac
done
case "$distro" in arch|ubuntu) distros="$distro" ;; both) distros="arch ubuntu" ;; *) die "--distro is arch, ubuntu or both" ;; esac
[[ -z "$ticket" || "$ticket" =~ ^HIMMEL-[0-9]+$ ]] || die "--ticket must look like HIMMEL-NNNN"
[ "$(uname -s)" = Linux ] || die "Linux-only: needs GNU date, comm, tar and sha256sum"
command -v podman >/dev/null 2>&1 || die "podman is not installed"
command -v jq >/dev/null 2>&1 || die "jq is required"
[ "$(podman info --format '{{.Host.Security.Rootless}}' 2>/dev/null)" = true ] || die "rootless podman is required"
src="$(cd "$src" 2>/dev/null && git rev-parse --show-toplevel 2>/dev/null)" || die "--src is not a git work tree"

head_sha="$(git -C "$src" rev-parse HEAD 2>/dev/null)" || die "no HEAD in $src"
base_sha="$(git -C "$src" merge-base origin/main HEAD 2>/dev/null)" || base_sha="$head_sha"

# shellcheck disable=SC2016
default_cmd='
rc=0
CI=1 JIRA_PROJECT_KEY=POC bash scripts/setup.sh || rc=$?
echo "T2-SETUP-RC=$rc"
[ "$rc" -eq 0 ] || exit "$rc"
dj=$(bash scripts/himmel-doctor.sh --json 2>/dev/null)
drc=$?
fails=$(printf "%s\n" "$dj" | jq -rs "if length == 0 then -1 else [.[] | select(.sev == \"FAIL\")] | length end") || fails=-1
[ "$drc" -eq 0 ] || [ "${fails:-0}" -gt 0 ] || fails=-1
echo "T2-DOCTOR-FAIL=${fails:--1}"
bash scripts/uninstall.sh --yes --skip-plugins
urc=$?
echo "T2-UNINSTALL-RC=$urc"
[ "${fails:--1}" = 0 ] && [ "$urc" = 0 ]
'
custom=1
[ -n "$cmd" ] || { cmd="$default_cmd"; custom=0; }

stage="$(himmel_tmp_mkdir t2-podman)" || die "cannot make a disk-backed scratch dir (himmel_tmp_mkdir)"
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/src" "$stage/ctx" || exit 2

git clone --local --no-hardlinks --no-checkout -q "$src" "$stage/src" || die "git clone --local failed"
git -C "$stage/src" checkout -q --detach "$head_sha" 2>/dev/null \
    || { git -C "$stage/src" fetch -q "$src" HEAD && git -C "$stage/src" checkout -q --detach "$head_sha"; } \
    || die "cannot check out $head_sha in the clone"
if [ "$dirty" = 1 ]; then
    tar_ex=()
    while IFS= read -r line; do tar_ex+=("$line"); done < <(vm_guest_tar_excludes)
    (cd "$src" && git ls-files -z --cached --others --exclude-standard \
        | while IFS= read -r -d '' f; do p="$f"; while [[ "$p" == */* ]]; do p="${p%/*}"; [ ! -L "$p" ] || continue 2; done; if [ -e "$f" ] || [ -L "$f" ]; then printf '%s\0' "$f"; fi; done) \
        | LC_ALL=C sort -zu >"$stage/overlay.list" || die "cannot list the working tree"
    git -C "$stage/src" ls-files -z | LC_ALL=C sort -z | LC_ALL=C comm -z -23 - "$stage/overlay.list" \
        | (cd "$stage/src" && xargs -0 -r rm -f --) || die "cannot drop removed files from the staged tree"
    find "$stage/src" -mindepth 1 -type d -empty ! -path "$stage/src/.git/*" -delete || die "cannot drop emptied folders from the staged tree"
    (cd "$src" && tar -c "${tar_ex[@]}" --null -T "$stage/overlay.list") \
        | tar -x -C "$stage/src" || die "staging the working tree failed"
    (cd "$src" && while IFS= read -r -d '' f; do case "$f" in .env.example|*/.env.example) printf '%s\0' "$f" ;; esac; done <"$stage/overlay.list" \
        | tar -c --null -T -) | tar -x -C "$stage/src" || die "staging .env.example failed"
fi

hits="$(find "$stage/src" \( -name '.env' -o -name '.env.*' \) ! -name '.env.example' | head -5)"
if [ -n "$hits" ]; then
    printf 'REFUSING: .env files in the staged tree (not mounting):\n%s\n' "$hits" >&2
    exit 2
fi
vm_guest_scan "$stage/src" full >&2 || { echo "REFUSING: secret-bearing files in the staged tree (not mounting)" >&2; exit 2; }
chmod -R a+rX "$stage/src" || exit 2

staged_real="$(cd "$stage/src" && pwd -P)" || exit 2
for d in jira bitbucket; do
    mkdir -p "$stage/ctx/$d" || exit 2
    from="$stage/src/scripts/$d"
    if [ -f "$from/package-lock.json" ]; then
        [ "$(cd "$from" && pwd -P)" = "$staged_real/scripts/$d" ] || die "$d package manifests must stay inside the staged tree"
    else
        from="$harness_root/scripts/$d"
    fi
    [ ! -L "$from/package.json" ] && [ ! -L "$from/package-lock.json" ] || die "$d package manifests must be regular files"
    cp "$from/package.json" "$from/package-lock.json" "$stage/ctx/$d/" || die "missing $d lockfile"
done

verify_root="${HIMMEL_VERIFY_DIR:-$HOME/.himmel/verify}"
out_dir="$verify_root/$head_sha"
mkdir -p "$out_dir" || exit 2
suffix=""
[ "$dirty" = 0 ] || suffix="-dirty"
[ "$custom" = 0 ] || suffix="$suffix-custom"

leg() {
    local dist="$1" cf="$here/Containerfile.$1" log="$stage/$1.log" key tag started t0 t1 rc image df ur
    key="$(cat "$cf" "$stage/ctx/jira/package-lock.json" "$stage/ctx/jira/package.json" "$stage/ctx/bitbucket/package-lock.json" "$stage/ctx/bitbucket/package.json" | sha256sum | cut -c1-12)"
    tag="himmel-t2-$dist:$key"
    t0="$(now_ms)"
    if [ "$rebuild" = 1 ] || ! podman image exists "$tag"; then
        podman build -q -t "$tag" -f "$cf" "$stage/ctx" >"$stage/$dist.build.log" 2>&1 \
            || { echo "t2-podman: $dist image build failed:" >&2; cat "$stage/$dist.build.log" >&2; return 2; }
    fi
    t1="$(now_ms)"
    echo "t2 $dist: image $tag ready in $((t1 - t0)) ms"
    image="$(podman image inspect --format '{{.Id}}' "$tag")" && [ -n "$image" ] || return 2
    started="$(iso_now)"
    t0="$(now_ms)"
    podman run --rm --network none --pull=never --cap-drop all --security-opt no-new-privileges \
        --timeout "${T2_TIMEOUT:-300}" \
        -v "$stage/src:/src:ro" \
        -e HOME=/work/home -e CI=1 -e JIRA_PROJECT_KEY=POC \
        -e GIT_AUTHOR_NAME=t2-canary -e GIT_AUTHOR_EMAIL=t2-canary@example.invalid \
        -e GIT_COMMITTER_NAME=t2-canary -e GIT_COMMITTER_EMAIL=t2-canary@example.invalid \
        -e npm_config_offline=true -e npm_config_audit=false -e npm_config_fund=false \
        -e "T2_CMD=$cmd" \
        "$image" bash -c 'cp -a /src /work/himmel && cd /work/himmel && exec bash -c "$T2_CMD"' >"$log" 2>&1
    rc=$?
    t1="$(now_ms)"
    df=null ur=null
    if [ "$custom" = 0 ]; then
        df="$(sed -n 's/^T2-DOCTOR-FAIL=//p' "$log" | tail -1)"
        ur="$(sed -n 's/^T2-UNINSTALL-RC=//p' "$log" | tail -1)"
        df="${df:-null}" ur="${ur:-null}"
        if [ "$rc" = 0 ] && { [ "$df" != 0 ] || [ "$ur" != 0 ]; }; then rc=1; fi
    fi
    jq -n --arg distro "$dist" --arg digest "sha256:$image" --argjson dirty "$dirty" --arg head "$head_sha" --arg base "$base_sha" \
        --argjson rc "$rc" --argjson wall "$((t1 - t0))" --argjson df "$df" --argjson ur "$ur" \
        --arg started "$started" --arg ended "$(iso_now)" --arg ticket "$ticket" \
        '{schema: 1, tier: "T2", distro: $distro, image_digest: $digest, head: $head, base: $base,
          rc_head: $rc, wall_ms: $wall, doctor_fail_count: $df, uninstall_rc: $ur, net: "none",
          creds: [], started: $started, ended: $ended, cost_usd: 0}
         + (if $ticket == "" then {} else {ticket: $ticket} end)
         + (if $dirty == 1 then {dirty: true} else {} end)' >"$out_dir/t2-$dist$suffix.json" || return 2
    if [ "$rc" = 0 ]; then
        echo "t2 $dist: PASS run=$((t1 - t0)) ms doctor_fail=$df uninstall_rc=$ur"
        [ "$custom" = 1 ] && cat "$log"
        return 0
    fi
    echo "t2 $dist: FAIL rc=$rc run=$((t1 - t0)) ms doctor_fail=$df uninstall_rc=$ur" >&2
    cat "$log" >&2
    return 1
}

total0="$(now_ms)"
pids=()
for d in $distros; do
    leg "$d" &
    pids+=("$!")
done
status=0
for i in "${!pids[@]}"; do
    wait "${pids[$i]}" || { rc=$?; [ "$rc" -gt "$status" ] && status="$rc"; }
done
echo "t2 total: $(($(now_ms) - total0)) ms, artifacts in $out_dir"
exit "$status"
