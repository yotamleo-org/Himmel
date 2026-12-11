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
Usage: t2-podman.sh --build [--distro arch|ubuntu|arch,ubuntu]
       t2-podman.sh [--ref <sha>] [--distro arch|ubuntu|arch,ubuntu|both] [--ticket TEST-<n>]
                    [--cmd "<cmd>"] [--dirty] [--src <repo>]

Runs setup.sh, himmel-doctor.sh --json (0 FAIL) and uninstall.sh --yes --skip-plugins
(rc 0) inside rootless Podman, --network none, on Arch and Ubuntu concurrently.
Linux hosts only. Prints one line per distro:  T2 <distro> PASS|FAIL <step> <seconds>s

  --build    build the images (the only step that uses the network), tagged
             himmel-t2-<distro>:<key>; <key> is the first 12 hex of the sha256 over the
             distro's Containerfile and this checkout's scripts/jira and scripts/bitbucket
             package-lock.json
  --ref      the commit to verify (default: HEAD of --src); a git archive of it is mounted :ro
  --cmd      run this instead, in a writable copy of the tree at /work/himmel
  --dirty    stage the working tree (tracked + untracked, secrets excluded), not a ref
  --src      repo to verify (default: this checkout)

The checkout is never mounted: the staged copy is scanned for .env* and *.local.json,
refused on any hit, then mounted :ro at /src. A run never builds or fetches: an image
missing for the current key exits 2 with image-missing <key>.
Artifact: ${HIMMEL_VERIFY_DIR:-~/.himmel/verify}/<head>/t2-<distro>.json
(-dirty and -custom are appended for --dirty and --cmd runs, so they never replace it)
Exit: 0 every distro passed, 1 a distro failed, 2 cannot run (no Podman, image-missing, refused, usage).
EOF
}

die() { echo "t2-podman: $1" >&2; exit 2; }
now_ms() { date +%s%3N; }
iso_now() { date -u +%Y-%m-%dT%H:%M:%S.%3NZ; }
image_key() {
    cat "$here/t2/Containerfile.$1" "$harness_root/scripts/jira/package-lock.json" "$harness_root/scripts/bitbucket/package-lock.json" \
        | sha256sum | cut -c1-12
}

distro=both ticket="" cmd="" build=0 dirty=0 ref="" src="$harness_root"
while [ $# -gt 0 ]; do
    case "$1" in
        --distro) [ $# -ge 2 ] || die "--distro needs a value"; distro="$2"; shift 2 ;;
        --ticket) [ $# -ge 2 ] || die "--ticket needs a value"; ticket="$2"; shift 2 ;;
        --cmd)    [ $# -ge 2 ] || die "--cmd needs a value"; cmd="$2"; shift 2 ;;
        --src)    [ $# -ge 2 ] || die "--src needs a value"; src="$2"; shift 2 ;;
        --ref)    [ $# -ge 2 ] || die "--ref needs a value"; ref="$2"; shift 2 ;;
        --build)  build=1; shift ;;
        --dirty)  dirty=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; die "unknown argument: $1" ;;
    esac
done
[ "$distro" != both ] || distro="arch,ubuntu"
distros=""
for d in $(printf '%s' "$distro" | tr ',' ' '); do
    case "$d" in arch|ubuntu) distros="$distros $d" ;; *) die "--distro is arch, ubuntu, arch,ubuntu or both" ;; esac
done
[ -n "$distros" ] || die "--distro needs a value"
[[ -z "$ticket" || "$ticket" =~ ^[A-Z][A-Z0-9]*-[0-9]+$ ]] || die "--ticket must look like KEY-<n>"
[ -z "$ref" ] || [ "$dirty" = 0 ] || die "--ref and --dirty name two different sources"
[ "$build" = 0 ] || { [ -z "$ref$cmd" ] && [ "$dirty" = 0 ]; } || die "--build takes only --distro"
[ "$(uname -s)" = Linux ] || die "Linux-only: needs GNU date, comm, tar and sha256sum"
command -v podman >/dev/null 2>&1 || die "podman is not installed"
[ "$(podman info --format '{{.Host.Security.Rootless}}' 2>/dev/null)" = true ] || die "rootless podman is required"

if [ "$build" = 1 ]; then
    stage="$(himmel_tmp_mkdir t2-podman-build)" || die "cannot make a disk-backed scratch dir (himmel_tmp_mkdir)"
    trap 'rm -rf "$stage"' EXIT
    for d in jira bitbucket; do
        mkdir -p "$stage/ctx/$d" || exit 2
        [ -f "$harness_root/scripts/$d/package.json" ] && [ ! -L "$harness_root/scripts/$d/package.json" ] \
            && [ -f "$harness_root/scripts/$d/package-lock.json" ] && [ ! -L "$harness_root/scripts/$d/package-lock.json" ] \
            || die "$d package manifests must be regular files"
        cp "$harness_root/scripts/$d/package.json" "$harness_root/scripts/$d/package-lock.json" "$stage/ctx/$d/" || exit 2
    done
    pids=()
    for d in $distros; do
        tag="himmel-t2-$d:$(image_key "$d")"
        ( podman build -q -t "$tag" -f "$here/t2/Containerfile.$d" "$stage/ctx" >"$stage/$d.build.log" 2>&1 \
            && echo "T2 build $d $tag" ) &
        pids+=("$!")
    done
    status=0
    for i in "${!pids[@]}"; do
        wait "${pids[$i]}" || { status=2; echo "t2-podman: image build failed" >&2; }
    done
    [ "$status" = 0 ] || for d in $distros; do cat "$stage/$d.build.log" >&2; done
    exit "$status"
fi

jq --version >/dev/null 2>&1 || die "jq is required"
for d in $distros; do
    podman image exists "himmel-t2-$d:$(image_key "$d")" || die "image-missing $(image_key "$d") ($d: run t2-podman.sh --build)"
done
src="$(cd "$src" 2>/dev/null && git rev-parse --show-toplevel 2>/dev/null)" || die "--src is not a git work tree"

head_sha="$(git -C "$src" rev-parse --verify "${ref:-HEAD}^{commit}" 2>/dev/null)" || die "no commit ${ref:-HEAD} in $src"
base_sha="$(git -C "$src" merge-base origin/main "$head_sha" 2>/dev/null)" || base_sha="$head_sha"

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
mkdir -p "$stage/src" || exit 2

if [ "$dirty" = 1 ]; then
    git clone --local --no-hardlinks --no-checkout -q "$src" "$stage/src" || die "git clone --local failed"
    git -C "$stage/src" checkout -q --detach "$head_sha" 2>/dev/null \
        || { git -C "$stage/src" fetch -q "$src" HEAD && git -C "$stage/src" checkout -q --detach "$head_sha"; } \
        || die "cannot check out $head_sha in the clone"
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
else
    git -C "$src" archive --format=tar "$head_sha" | tar -x -C "$stage/src" || die "git archive of $head_sha failed"
fi

hits="$(find "$stage/src" \( -name '.env' -o -name '.env.*' \) ! -name '.env.example' | head -5)"
if [ -n "$hits" ]; then
    printf 'REFUSING: .env files in the staged tree (not mounting):\n%s\n' "$hits" >&2
    exit 2
fi
vm_guest_scan "$stage/src" full >&2 || { echo "REFUSING: secret-bearing files in the staged tree (not mounting)" >&2; exit 2; }
chmod -R a+rX "$stage/src" || exit 2

verify_root="${HIMMEL_VERIFY_DIR:-$HOME/.himmel/verify}"
out_dir="$verify_root/$head_sha"
mkdir -p "$out_dir" || exit 2
suffix=""
[ "$dirty" = 0 ] || suffix="-dirty"
[ "$custom" = 0 ] || suffix="$suffix-custom"

leg() {
    local dist="$1" log="$stage/$1.log" tag started t0 t1 rc image df ur sr step
    tag="himmel-t2-$dist:$(image_key "$dist")"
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
        "$image" bash -c 'cp -a /src /work/himmel && cd /work/himmel && git init -q && exec bash -c "$T2_CMD"' >"$log" 2>&1
    rc=$?
    t1="$(now_ms)"
    df=null ur=null step=run
    if [ "$custom" = 0 ]; then
        sr="$(sed -n 's/^T2-SETUP-RC=//p' "$log" | tail -1)"
        df="$(sed -n 's/^T2-DOCTOR-FAIL=//p' "$log" | tail -1)"
        ur="$(sed -n 's/^T2-UNINSTALL-RC=//p' "$log" | tail -1)"
        df="${df:-null}" ur="${ur:-null}"
        if [ "$rc" = 0 ] && { [ "$df" != 0 ] || [ "$ur" != 0 ]; }; then rc=1; fi
        if [ "$rc" = 0 ]; then step=uninstall
        elif [ "$sr" != 0 ]; then step=setup
        elif [ "$df" != 0 ]; then step=doctor
        else step=uninstall
        fi
    elif [ "$rc" = 0 ]; then step=cmd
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
        echo "T2 $dist PASS $step $(((t1 - t0 + 500) / 1000))s"
        [ "$custom" = 1 ] && cat "$log"
        return 0
    fi
    echo "T2 $dist FAIL $step $(((t1 - t0 + 500) / 1000))s"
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
echo "t2-podman: total $(($(now_ms) - total0)) ms, artifacts in $out_dir" >&2
exit "$status"
