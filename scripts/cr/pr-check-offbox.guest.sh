#!/usr/bin/env bash
# pr-check-offbox.guest.sh — runs inside a boat sandbox, sent by pr-check-offbox.sh: tests one exact git tree and prints one OFFBOX1 line.
# Usage: bash guest.sh, in the payload folder that holds meta, pins, tree.pack and list. Its own files live beside that folder.
# shellcheck disable=SC2015
set -uo pipefail
umask 022
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_PREFIX \
    GIT_IMPLICIT_WORK_TREE GIT_GRAFT_FILE GIT_REPLACE_REF_BASE GIT_SHALLOW_FILE GIT_CONFIG GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT
die() { echo "offbox-guest: $*" >&2; exit 1; }

[ "$(id -u)" != 0 ] || die "refused root, for which some suites skip cases"
payload=$PWD
root="${payload%/*}/himmel-offbox"
mode="" url="" base="" commit="" nonce="" jobs="" anchor="" main="" caps=()
while IFS='=' read -r key value; do
    case "$key" in
        mode) mode=$value ;;
        url) url=$value ;;
        base) base=$value ;;
        commit) commit=$value ;;
        tree) ;;
        nonce) nonce=$value ;;
        jobs) jobs=$value ;;
        anchor) anchor=$value ;;
        main) main=$value ;;
        SUITE_TIMEOUT | SUITE_RUN_BUDGET) caps+=("$key=$value") ;;
        *) die "unknown meta key $key" ;;
    esac
done <meta || die "cannot read meta"
case "$mode" in
    batch) [ -n "$nonce" ] && [ -n "$jobs" ] ;;
    setup) [ -n "$anchor" ] && [ -n "$main" ] ;;
    *) false ;;
esac && [ -n "$url" ] && [ -n "$base" ] && [ -n "$commit" ] || die "meta is not whole"
if [ "$mode" = setup ]; then
    export GIT_CONFIG_NOSYSTEM=1 GIT_ATTR_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_COUNT=2 \
        GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0=/dev/null GIT_CONFIG_KEY_1=core.attributesFile GIT_CONFIG_VALUE_1=/dev/null
fi
run="$root/run"
mkdir -p "$root/dl" && rm -rf "${run:?}" && mkdir "$run" || die "cannot make a run folder"
co="$run/himmel" result="$run/result" locks="$run/locks"
mkdir "$run/bin" "$run/node" "$run/bin/goroot" "$run/unzip" "$run/home" "$run/tmp" "$locks" "$result" || die "cannot make a run folder"

pinned() {
    local sum
    [ -f "$1" ] && [ ! -L "$1" ] && sum=$(sha256sum <"$1") || return 1
    case ",$2," in *",${sum%% *},"*) return 0 ;; esac
    return 1
}
while IFS=$'\t' read -r name _ from sums; do
    pinned "$root/dl/$name" "$sums" && continue
    rm -rf "${root:?}/dl/$name" && curl -fsSL --retry 3 -o "$root/dl/$name" "$from" </dev/null && pinned "$root/dl/$name" "$sums" ||
        die "cannot download $name as pinned"
done <pins || die "cannot read pins"
tar -xJf "$root/dl/node" -C "$run/node" --strip-components=1 &&
    unzip -q "$root/dl/bun" -d "$run/unzip" && install -m 755 "$run"/unzip/bun-*/bun "$run/bin/bun" && ln -s bun "$run/bin/bunx" &&
    install -m 755 "$root/dl/shfmt" "$run/bin/shfmt" &&
    unzip -q "$root/dl/shellcheck" -d "$run/unzip" && install -m 755 "$run"/unzip/shellcheck_py-*/scripts/shellcheck "$run/bin/shellcheck" &&
    unzip -q "$root/dl/ruff" -d "$run/unzip" && install -m 755 "$run"/unzip/ruff-*/scripts/ruff "$run/bin/ruff" &&
    tar -xzf "$root/dl/go" --no-same-owner -C "$run/bin/goroot" --strip-components=1 && ln -s goroot/bin/go "$run/bin/go" && ln -s goroot/bin/gofmt "$run/bin/gofmt" &&
    { [ ! -f "$run/bin/goroot/go.env" ] || sed '/^GOTOOLCHAIN=/d; /^GOMODCACHE=/d' "$run/bin/goroot/go.env"; } >"$run/go.env" &&
    printf '\nGOMODCACHE=%s\nGOTOOLCHAIN=local\n' "$run/bin/gomod" >>"$run/go.env" && cp "$run/go.env" "$run/bin/goroot/go.env" &&
    tar -xzf "$root/dl/uv" --no-same-owner -C "$run/bin" --strip-components=1 &&
    install -m 755 "$root/dl/claude" "$run/bin/claude" ||
    die "cannot unpack the tools"
for tool in go uv claude; do
    want=$(awk -F '\t' -v tool="$tool" '$1 == tool { print $2 }' pins)
    case "$tool" in
        go) found=$(HOME="$run/home" GOTOOLCHAIN=local "$run/bin/go" version | awk 'NR == 1 { sub(/^go/, "", $3); print $3 }') || found="" ;;
        uv) found=$(HOME="$run/home" "$run/bin/uv" --version | awk 'NR == 1 { print $2 }') || found="" ;;
        claude) found=$(HOME="$run/home" DISABLE_AUTOUPDATER=1 "$run/bin/claude" --version | awk 'NR == 1 { print $1 }') || found="" ;;
    esac
    [ -n "$want" ] && [ "$found" = "$want" ] || die "not run: $tool wanted ${want:-no pin}, found ${found:-none}"
done

mirror="$root/mirror-$(printf '%s' "$url" | sha256sum | cut -c1-12).git" || die "cannot name the mirror"
[ -d "$mirror" ] || git clone -q --bare "$url" "$mirror" || die "cannot clone the public repository"
git -C "$mirror" cat-file -e "$base^{commit}" 2>/dev/null || git -C "$mirror" fetch -q "$url" '+refs/heads/*:refs/heads/*' || die "cannot fetch from the public repository"
git -C "$mirror" cat-file -e "$base^{commit}" 2>/dev/null || die "the base commit is not public"
default=$(git -C "$mirror" symbolic-ref --short HEAD) &&
    git clone -q --no-checkout "$mirror" "$co" && cd "$co" &&
    git index-pack --fix-thin --stdin <"$payload/tree.pack" >/dev/null &&
    git checkout -q -B offbox "$commit" &&
    git remote set-url origin "$url" && git update-ref "refs/remotes/origin/$default" "$base" &&
    git symbolic-ref refs/remotes/origin/HEAD "refs/remotes/origin/$default" || die "cannot check out the tree"

tree_on_disk() (
    export GIT_INDEX_FILE="$run/index.$1"
    git read-tree "$commit" && git add -A && git write-tree
)
for module in core controlplane; do
    [ -f "$co/$module/go.mod" ] && [ ! -L "$co/$module" ] && [ ! -L "$co/$module/go.mod" ] && [ ! -L "$co/$module/go.sum" ] || continue
    mkdir "$run/tmp/mod-$module" && cp "$co/$module/go.mod" "$run/tmp/mod-$module/" &&
        { [ ! -f "$co/$module/go.sum" ] || cp "$co/$module/go.sum" "$run/tmp/mod-$module/"; } || die "cannot copy the Go module files of $module"
    (cd "$run/tmp/mod-$module" && HOME="$run/home" GOTOOLCHAIN=local GOWORK=off GOFLAGS=-modcacherw GOPROXY=https://proxy.golang.org GOVCS='*:off' GOMODCACHE="$run/bin/gomod" "$run/bin/go" mod download) </dev/null >&2 ||
        echo "offbox-guest: cannot download the Go modules of $module, its suites run without them" >&2
    rm -rf "${run:?}/tmp/mod-$module"
done
before=$(tree_on_disk before) || die "cannot hash the checkout before the suites"
if [ "$mode" = setup ]; then
    install -m 755 "$root/dl/jq" "$run/bin/jq" && tar -xzf "$root/dl/gitleaks" --no-same-owner -C "$run/bin" gitleaks && ln -s "$(command -v python3)" "$run/bin/python" || die "cannot unpack the tools"
    env="$run/bin/pre-commit-env"
    cat >"$run/bin/pre-commit-python" <<'LAUNCH' &&
#!/bin/sh
exec "${0%/*}/pre-commit-env/bin/python" -I -B "$@"
LAUNCH
        printf '%s\n' '#!/usr/bin/env pre-commit-python' 'import runpy' 'runpy.run_module("pre_commit", run_name="__main__", alter_sys=True)' >"$run/bin/pre-commit" &&
        chmod 755 "$run/bin/pre-commit-python" "$run/bin/pre-commit" || die "cannot set up pre-commit"
    python3 -I -m venv --without-pip --system-site-packages "$env" && site=$("$env/bin/python" -I -B -c 'import sysconfig; print(sysconfig.get_path("purelib"))') &&
        for wheel in precommit cfgv identify distlib virtualenv nodeenv filelock platformdirs pythondiscovery packaging; do unzip -oq "$root/dl/$wheel" -d "$site" || die "cannot unpack $wheel"; done &&
        rm -f "$env"/bin/[Aa]ctivate* && grep -v '^command = ' "$env/pyvenv.cfg" >"$env/pyvenv.new" && mv "$env/pyvenv.new" "$env/pyvenv.cfg" &&
        PATH="$run/bin:$PATH" "$run/bin/pre-commit" --version >/dev/null && "$env/bin/python" -I -B -c 'import virtualenv, nodeenv' || die "cannot set up pre-commit"
    for public in "$anchor" "$main"; do
        git -C "$mirror" cat-file -e "$public^{commit}" 2>/dev/null || git -C "$mirror" fetch -q "$url" '+refs/heads/*:refs/heads/*' || die "cannot fetch from the public repository"
        git -C "$mirror" cat-file -e "$public^{commit}" 2>/dev/null || die "the station's main commit is not public"
    done
    if grep -q $'^java\t' "$payload/pins"; then
        { git cat-file -e "$anchor^{commit}" 2>/dev/null || git fetch -q "$mirror" "$anchor"; } || die "cannot fetch the station's main commit into the checkout"
        mkdir "$run/java" "$run/tla" && tar -xzf "$root/dl/java" --no-same-owner -C "$run/java" --strip-components=1 &&
            install -m 644 "$root/dl/tlc" "$run/tla/tla2tools.jar" || die "cannot unpack Java and TLC"
    fi
    git clone -q --no-checkout "$mirror" "$run/anchor" && git -C "$run/anchor" checkout -q --detach "$anchor" && git -C "$run/anchor" remote set-url origin "$url" || die "cannot check out the station's main commit"
    printf '%s\n' "$before"
    exit 0
fi

{ echo 'mode impacted'; sed 's/^/suite /' "$payload/list"; } >"$run/bin/keep-floor-list" || die "cannot write the list of the suites that run together"
suite_env=(env -i PATH="$run/bin:$run/node/bin:$PATH" HOME="$run/home" TMPDIR="$run/tmp" USER="$(id -un)" LANG=C.UTF-8
    SUITE_TIER_MODE=all KEEP_FLOOR_GROUP2=names KEEP_FLOOR_MANIFEST="$run/bin/keep-floor-list" SUITE_MANIFEST="$result/manifest" FAIL_LOG_DIR="$result/fail-logs"
    SUITE_LOCK_WAIT=60 SUITE_LOCK_DIR="$locks/scan" SUITE_HOST_LOCK="$locks/host" HIMMEL_SUITE_SEMAPHORE_DIR="$locks/slots"
    HIMMEL_TMP_ROOT="$run/tmp" HIMMEL_REQUIRE_SHFMT=1 GOMODCACHE="$run/bin/gomod" GOTOOLCHAIN=local ${caps[@]+"${caps[@]}"})
[ "$("${suite_env[@]}" bash -c '. scripts/lib/suite-bwrap.sh && suite_bwrap_decide /dev/null/offbox')" = bwrap ] || jobs=1
"${suite_env[@]}" SUITE_JOBS="$jobs" bash scripts/ci/run-shell-tests.sh --only-list "$payload/list" . </dev/null >"$result/log" 2>&1
code=$?
after=$(tree_on_disk after) || die "cannot hash the checkout after the suites"

encoded() {
    if [ -f "$1" ]; then base64 <"$1" | tr -d '\n' | jq -Rs .; else echo null; fi >"$run/$2.json" # read-sink-ok: every caller names a file the guest's own runner wrote under $result
}
encoded "$result/log" log && encoded "$result/manifest" manifest && encoded "$result/canary.status" status &&
    encoded "$result/fail-logs/.run-complete" complete && encoded "$result/fail-logs/skip-passes.txt" skips &&
    git diff --name-only --no-renames -z "$before" "$after" | jq -Rs 'split("\u0000") | map(select(. != "")) | .[:20]' >"$run/changed.json" ||
    die "cannot collect the result"
jq -cn --arg nonce "$nonce" --arg before "$before" --arg after "$after" --argjson exit "$code" --slurpfile changed "$run/changed.json" \
    --slurpfile log "$run/log.json" --slurpfile manifest "$run/manifest.json" --slurpfile status "$run/status.json" \
    --slurpfile complete "$run/complete.json" --slurpfile skips "$run/skips.json" \
    '{nonce: $nonce, before: $before, after: $after, changed: $changed[0], exit: $exit,
      files: {log: $log[0], manifest: $manifest[0], status: $status[0], complete: $complete[0], skips: $skips[0]}}' |
    base64 | tr -d '\n' >"$run/frame" || die "cannot build the result"
printf 'OFFBOX1 %s %s\n' "$(sha256sum <"$run/frame" | cut -d ' ' -f 1)" "$(cat "$run/frame")" || die "cannot print the result"
