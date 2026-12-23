#!/usr/bin/env bash
# pr-check-offbox.sh — runs listed shell suites of one exact git tree on a boat sandbox and judges the result on the station.
# Usage: pr-check-offbox.sh enabled | run --mode batch --base <sha> --head <sha> --list <file> --jobs <n> --out <new dir> [--cap SUITE_TIMEOUT|SUITE_RUN_BUDGET=<n>]...
# Exit: 0 <out> holds one finished run on the head's tree, and <out>/verdicts, where a suite without a row has no verdict; 2 usage; 3 the operator's setting is off; 75 no run counts and <out> is empty.
# shellcheck disable=SC2015
set -uo pipefail
if ! { [ -r "${BASH_SOURCE[0]%/*}/../hooks/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/../hooks/lib/hook-jq.sh"; } 2>/dev/null; then echo "pr-check-offbox.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi

enabled() {
    local cfg="${HOME:-}/.himmel/config.json"
    [ -f "$cfg" ] && [ ! -L "$cfg" ] && [ "$(jq -r '.policy.PREPUBLISH_OFFBOX // empty' "$cfg")" = boat ]
}
enabled || exit 3

die() { echo "pr-check-offbox: $*" >&2; exit 2; }
verb=${1:-}
[ "$#" = 0 ] || shift
case "$verb" in
    enabled) [ "$#" = 0 ] || die "enabled takes no arguments"; exit 0 ;;
    run) ;;
    *) die "usage: pr-check-offbox.sh enabled | run --mode batch --base <sha> --head <sha> --list <file> --jobs <n> --out <new dir> [--cap NAME=VALUE]..." ;;
esac
mode="" base="" head="" list="" jobs="" out="" caps=""
while [ "$#" -gt 0 ]; do
    [ "$#" -ge 2 ] || die "$1 needs a value, or is unknown"
    case "$1" in
        --mode) [ "$2" = batch ] || die "unknown mode $2"; mode=$2 ;;
        --base) base=$2 ;;
        --head) head=$2 ;;
        --list) list=$2 ;;
        --jobs) [[ "$2" =~ ^[1-9][0-9]?$ ]] || die "--jobs takes a number from 1 to 99"; jobs=$2 ;;
        --out) out=$2 ;;
        --cap) [[ "$2" =~ ^(SUITE_TIMEOUT|SUITE_RUN_BUDGET)=[1-9][0-9]{0,5}$ ]] || die "unknown cap $2"; caps="$caps$2"$'\n' ;;
        *) die "unknown option $1" ;;
    esac
    shift 2
done
[ -n "$mode" ] && [ -n "$jobs" ] && [ -f "$list" ] && [ -n "$out" ] || die "run needs --mode, --base, --head, --list, --jobs and --out"
[[ "$base $head" =~ ^[0-9a-f]{40}\ [0-9a-f]{40}$ ]] || die "--base and --head take full commit ids"
case "${HIMMEL_REPO:-}" in /*) ;; *) die "use an absolute HIMMEL_REPO" ;; esac
. "$HIMMEL_REPO/scripts/lib/git-clean.sh" || exit 2
. "$HIMMEL_REPO/scripts/lib/prim.sh" || exit 2
. "$HIMMEL_REPO/scripts/vm/boat/lib/boat-fence.sh" || exit 2
git_env_scrub
export GIT_NO_REPLACE_OBJECTS=1 LC_ALL=C
common=$(git rev-parse --path-format=absolute --git-common-dir) || exit 2
tmp=$(tmpdir) || die "no scratch directory"
mkdir "$tmp/payload" && : >"$tmp/list" && : >"$tmp/verdicts" && : >"$tmp/stderr" || exit 2
mkdir "$out" || { rm -rf "$tmp"; die "--out must be a new directory"; }

tree="" reason=interrupted pool_pid=""
plain() { tr -cd '[:print:]' | cut -c1-600; }
audit() {
    local file="$common/offbox-runs.jsonl" lease line
    lease=$(sed -n 's/^boat-pool: \(started\|reused\) \([A-Za-z0-9_-]*\) .*/\1 \2/p' "$tmp/stderr" | tail -n 1)
    line=$(jq -cn --arg time "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg mode "$mode" --arg head "$head" --arg tree "$tree" --arg lease "$lease" \
        --argjson seconds "$SECONDS" --arg outcome "$reason" --rawfile list "$tmp/list" --rawfile verdicts "$tmp/verdicts" '
        ($verdicts | split("\n") | map(select(. != "") | split("\t"))) as $v
        | ($lease | split(" ")) as $l
        | {time: $time, mode: $mode, head: $head, tree: $tree, sandbox: ($l[1] // null), start: ({started: "new", reused: "reused"}[$l[0] // ""]),
           seconds: $seconds, outcome: $outcome,
           passed: [$v[] | select(.[1] == "pass") | .[0]], red: [$v[] | select(.[1] == "red") | .[0]],
           none: (($list | split("\n") | map(select(. != ""))) - [$v[][0]])}') &&
        [ ! -L "$file" ] && printf '%s\n' "$line" >>"$file" || echo "pr-check-offbox: cannot write the audit line to $file" >&2
}
# shellcheck disable=SC2329
on_exit() {
    local rc=$?
    trap - EXIT INT TERM
    [ -z "$pool_pid" ] || kill -TERM "$pool_pid" 2>/dev/null
    if [ "$rc" != 0 ]; then
        rm -rf "${out:?}"/*
        : >"$tmp/verdicts"
    fi
    audit
    rm -rf "$tmp"
    exit "$rc"
}
trap on_exit EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
refuse() {
    reason=$(printf '%s' "$*" | plain)
    printf 'OFFBOX none: %s\n' "$reason" >&2
    exit 75
}

[ -z "${HIMMEL_BOAT_TEST+x}" ] || refuse "HIMMEL_BOAT_TEST is set, so the pool would run the caller's CLI"
tree=$(git rev-parse --verify --quiet "$head^{tree}") || refuse "cannot read the head's tree"

git -c diff.relative=false diff --name-only --no-renames -z "$base" "$head" >"$tmp/diff" || refuse "cannot list the changed files"
: >"$tmp/changed"
while IFS= read -r -d '' path; do
    if secret_path "$path"; then refuse "the diff holds the fenced path $(printf '%q' "$path")"; fi
    printf '%s\n' "$path" >>"$tmp/changed" || refuse "cannot list the changed files"
done <"$tmp/diff" || refuse "cannot read the changed files"
[ -z "$path" ] || refuse "the list of changed files is cut off"

awk -F '\t' '
    FILENAME == ARGV[1] { touched[$0]; next }
    FILENAME == ARGV[2] {
        if ($1 != "offbox") next
        row[$2]
        n = split($3, file, " ")
        for (i = 1; i <= n; i++) if (file[i] in touched) home[$2]
        next
    }
    ($0 in row) && !($0 in home) && !($0 in touched) && !sent[$0]++
' "$tmp/changed" "$HIMMEL_REPO/scripts/ci/suite-reasons.tsv" "$list" >"$tmp/list" || refuse "cannot read the offbox rows"
[ -s "$tmp/list" ] || refuse "no suite may leave the station for this head"

url=$(git config --get remote.origin.url) || refuse "remote.origin.url is not set"
case "$url" in
    git@github.com:*) url="https://github.com/${url#git@github.com:}" ;;
    ssh://git@github.com/*) url="https://github.com/${url#ssh://git@github.com/}" ;;
esac
[[ "$url" =~ ^https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || refuse "remote.origin.url is not a plain github.com URL"

commit=$(GIT_AUTHOR_NAME=offbox GIT_AUTHOR_EMAIL=offbox@localhost GIT_AUTHOR_DATE='@0 +0000' \
    GIT_COMMITTER_NAME=offbox GIT_COMMITTER_EMAIL=offbox@localhost GIT_COMMITTER_DATE='@0 +0000' \
    git commit-tree "$tree" -p "$base" -m offbox </dev/null) || refuse "cannot make the commit to send"
printf '%s\n^%s\n' "$commit" "$base" | git pack-objects --revs --thin --stdout -q >"$tmp/payload/tree.pack" || refuse "cannot pack the head's tree"

pin() { sed -n "s/^ *$2=\"\{0,1\}\([A-Za-z0-9.]*\)\"\{0,1\}\$/\1/p" "$1" | awk 'NR == 1'; }
pin_rows() {
    local node_v node_sum bun_v bun_sum shfmt_v shfmt_sum check_v check_sums wheel=py2.py3-none-manylinux1_x86_64.manylinux2014_x86_64.manylinux_2_17_x86_64.manylinux_2_5_x86_64.whl
    node_v=$(pin "$HIMMEL_REPO/scripts/machine-setup/installer-pins.sh" NODE_VERSION)
    node_sum=$(pin "$HIMMEL_REPO/scripts/machine-setup/installer-pins.sh" NODE_TARBALL_SHA256)
    bun_v=$(pin "$HIMMEL_REPO/scripts/station-ops/gcp-worker.sh" BUN_VERSION)
    bun_sum=$(pin "$HIMMEL_REPO/scripts/station-ops/gcp-worker.sh" BUN_SHA256)
    shfmt_v=$(pin "$HIMMEL_REPO/.github/workflows/ci.yml" shfmt_ver)
    shfmt_sum=$(pin "$HIMMEL_REPO/.github/workflows/ci.yml" shfmt_sha)
    check_v=$(sed -n 's/^shellcheck-py==\([0-9.]*\).*/\1/p' "$HIMMEL_REPO/.github/ci-image/requirements-shellcheck.txt")
    check_sums=$(sed -n 's/^ *--hash=sha256:\([0-9a-f]*\).*/\1/p' "$HIMMEL_REPO/.github/ci-image/requirements-shellcheck.txt" | paste -sd, -)
    printf '%s\t%s\t%s\t%s\n' \
        node "$node_v" "https://nodejs.org/dist/v$node_v/node-v$node_v-linux-x64.tar.xz" "$node_sum" \
        bun "$bun_v" "https://github.com/oven-sh/bun/releases/download/bun-v$bun_v/bun-linux-x64.zip" "$bun_sum" \
        shfmt "$shfmt_v" "https://github.com/mvdan/sh/releases/download/v$shfmt_v/shfmt_v${shfmt_v}_linux_amd64" "$shfmt_sum" \
        shellcheck "$check_v" "https://files.pythonhosted.org/packages/py2.py3/s/shellcheck-py/shellcheck_py-$check_v-$wheel" "$check_sums"
}
pin_rows >"$tmp/payload/pins" &&
    [ "$(grep -cE $'^[a-z]+\t[0-9][0-9.]*\thttps://[^\t]+\t[0-9a-f]{64}(,[0-9a-f]{64})*$' "$tmp/payload/pins")" = 4 ] || refuse "cannot read the tool pins"

nonce=$(od -An -tx1 -N16 /dev/urandom | tr -d ' \n')
[ "${#nonce}" = 32 ] || refuse "cannot make a nonce"
printf '%s=%s\n' mode "$mode" url "$url" base "$base" commit "$commit" tree "$tree" nonce "$nonce" jobs "$jobs" >"$tmp/payload/meta" &&
    printf '%s' "$caps" >>"$tmp/payload/meta" &&
    cp "$tmp/list" "$tmp/payload/list" &&
    cp "$HIMMEL_REPO/scripts/cr/pr-check-offbox.guest.sh" "$tmp/payload/guest.sh" || refuse "cannot write the payload"

bash "$HIMMEL_REPO/scripts/vm/boat/boat-pool.sh" run --billed --pool prepublish --type default --timeout 3600 --wait-secs 120 \
    --payload "$tmp/payload" -- bash guest.sh </dev/null >"$tmp/stdout" 2>"$tmp/stderr" &
pool_pid=$!
wait "$pool_pid"
rc=$?
pool_pid=""

decode() { jq -rj --arg k "$1" 'if .type == $k then .data elif has($k) then .[$k] else empty end' "$tmp/stdout" 2>/dev/null; }
if [ "$rc" != 0 ]; then
    said=$(decode stderr | sed -n 's/^offbox-guest: //p' | tail -n 1)
    case "$rc" in 2 | 125) said=$(sed -n 's/^boat-pool: //p' "$tmp/stderr" | grep -v '^started \|^reused ' | tail -n 1) ;; esac
    case "$rc:$said" in
        *:) refuse "the sandbox run ended with exit $rc" ;;
        2:* | 125:*) refuse "$said" ;;
        *) refuse "the sandbox run ended with exit $rc: $said" ;;
    esac
fi

decode stdout >"$tmp/plain" || refuse "the sandbox's output is not readable"
found=$(grep -c '^OFFBOX1 ' "$tmp/plain")
[ "$found" = 1 ] || refuse "the sandbox printed $found result lines, not one"
[ -z "$(tail -c 1 "$tmp/plain")" ] || refuse "the sandbox's output is cut off"
awk '/^OFFBOX1 / { printf "%s", $3; exit NF != 3 }' "$tmp/plain" >"$tmp/frame" || refuse "the result line is malformed"
sha256() { if command -v sha256sum >/dev/null 2>&1; then sha256sum; else shasum -a 256; fi | cut -d ' ' -f 1; }
[ "$(sha256 <"$tmp/frame")" = "$(awk '/^OFFBOX1 / { print $2 }' "$tmp/plain")" ] || refuse "the result does not match its SHA-256"
base64 --decode <"$tmp/frame" >"$tmp/result" 2>/dev/null &&
    jq -e 'type == "object" and (.files | type) == "object" and (.changed | type) == "array" and (.exit | tostring | test("^[0-9]{1,3}$"))' "$tmp/result" >/dev/null 2>&1 ||
    refuse "the result is malformed"
result() { jq -r "$1" "$tmp/result"; }
[ "$(result .nonce)" = "$nonce" ] || refuse "the result belongs to another run"
[ "$(result .before)" = "$tree" ] || refuse "the sandbox did not test the head's tree"
[ "$(result .after)" = "$tree" ] || refuse "a suite changed the checkout: $(result '.changed | map(tostring) | join(" ")')"

keep() {
    case "$(jq -r --arg k "$1" '.files[$k] | type' "$tmp/result")" in
        null) ;;
        string) jq -j --arg k "$1" '.files[$k]' "$tmp/result" | base64 --decode >"$out/$2" ;;
        *) return 1 ;;
    esac
}
exit_code=$(result .exit)
mkdir "$out/fail-logs" && cp "$tmp/list" "$out/list" && printf '%s\n' "$exit_code" >"$out/exit" &&
    keep log canary.log && keep manifest manifest && keep status canary.status &&
    keep complete fail-logs/.run-complete && keep skips fail-logs/skip-passes.txt || refuse "cannot write the result"

ends_whole() { [ -z "$(tail -c 1 "$1")" ]; }
judge() {
    local log="$out/canary.log" manifest="$out/manifest" skips="$out/fail-logs/skip-passes.txt"
    case "$exit_code" in 0 | 1) ;; *) printf 'void\tthe runner ended with exit %s\n' "$exit_code"; return ;; esac
    [ -f "$log" ] && [ -f "$manifest" ] || { printf 'void\tthe log or the manifest is missing\n'; return; }
    [ -f "$skips" ] || skips=/dev/null
    ends_whole "$manifest" && ends_whole "$skips" || { printf 'void\tthe manifest or the skip list is cut off\n'; return; }
    awk -v code="$exit_code" '
        function void(why) { if (!voided) print "void\t" why; voided = 1; exit }
        function name(p) { sub(/ .*/, "", p); sub(/^\.\//, "", p); return p }
        FILENAME == ARGV[1] { sent[$0]; order[++total] = $0; next }
        FILENAME == ARGV[2] {
            sub(/^\.\//, "")
            if (!($0 in sent) || $0 in skipped) void("the skip list names a path that was not sent, or one twice")
            skipped[$0]; skips++
            next
        }
        FILENAME == ARGV[3] {
            if ($1 == "ran") {
                if (NF != 3 || !(name($3) in sent)) void("the manifest names a path that was not sent")
                rows[name($3)]++; ran[name($3)] = $2
            } else if ($1 == "skip" || $1 == "unrun" || $1 == "notfound") rows[name($2)]++
            next
        }
        /^== Summary ==$/ { summaries++ }
        summaries && /^ PASS: [0-9]+$/ { counts++; want = $2 }
        summaries && /^ skipped=[0-9]+ / { skip_counts++; want_skips = substr($1, 9) }
        /^\[PASS\] / { got++ }
        {
            if (match($0, /^\[[^]]*\] +/)) tag = substr($0, 2, index($0, "]") - 2)
            else if (match($0, /^CAP-[A-Z]+ /)) tag = "CAP"
            else next
            rest = substr($0, RLENGTH + 1)
            suite = name(rest)
            if (tag == "PASS" && rest ~ /^[^ ]+ \([0-9]+s\)$/) { pass[suite]++; seconds[suite] = rest }
            else if (tag == "FAIL" && rest ~ /^[^ ]+ \(rc=[0-9]+, [0-9]+s\)$/) { fail[suite]++; seconds[suite] = rest; rc[suite] = rest; sub(/.*\(rc=/, "", rc[suite]); sub(/,.*/, "", rc[suite]) }
            else if (tag == "RETRY") retry[suite]++
            else other[suite]++
        }
        END {
            if (voided) exit
            if (summaries != 1 || counts != 1 || skip_counts != 1) void("the log has no single whole summary")
            if (got + 0 != want + 0) void("the log has " got + 0 " pass lines, its summary says " want)
            if (skips + 0 != want_skips + 0) void("the skip list has " skips + 0 " suites, the summary says " want_skips)
            for (i = 1; i <= total; i++) {
                s = order[i]
                if (rows[s] != 1 || other[s] || s in skipped) continue
                sub(/.*[ (]/, "", seconds[s]); sub(/s\)$/, "", seconds[s])
                if (pass[s] == 1 && !fail[s] && !retry[s] && ran[s] == "0") print s "\tpass\t0\t" seconds[s]
                if (fail[s] == 1 && !pass[s] && retry[s] <= 1 && ran[s] == rc[s] && rc[s] + 0 >= 1 && rc[s] + 0 <= 123 && code == 1) print s "\tred\t" rc[s] "\t" seconds[s]
            }
        }
    ' "$tmp/list" "$skips" "$manifest" "$log"
}
judge >"$tmp/judged" || refuse "cannot judge the result"
reason=finished
if grep -q '^void' "$tmp/judged"; then
    reason="no verdicts: $(cut -f 2 "$tmp/judged" | plain)"
    echo "pr-check-offbox: $reason" >&2
else
    cp "$tmp/judged" "$tmp/verdicts" || refuse "cannot write the verdicts"
fi
cp "$tmp/verdicts" "$out/verdicts" || refuse "cannot write the verdicts"
