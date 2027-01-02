#!/usr/bin/env bash
# record-on-boat.sh - records both sides of a pull request (not a closed one) on a rented Boat or InstaBox machine and keeps that service's own record of the command.
#   record-on-boat.sh --ticket <KEY> --pr <N> --slug <owner/name> --out <dir> [--pin-ref <ref>] [--place boat|instabox]
# standalone-cli: operator — run by hand where gh works, to record a pull request's proof on a rented Boat or InstaBox machine
# shellcheck disable=SC2015,SC2016
set -uo pipefail
export LC_ALL=C BOAT_NO_UPDATE=1

BOX=himmel-rec
LIMIT=4096
LIFE=1800
INSTABOX_TEMPLATE=agent-browser

refuse() { printf 'EVIDENCE-REFUSED %s\n' "$1" >&2; exit 2; }
usage() { printf 'usage: record-on-boat.sh --ticket <KEY> --pr <N> --slug <owner/name> --out <dir> [--pin-ref <ref>] [--place boat|instabox]\n' >&2; exit 2; }
exec 3>&2
say() { printf 'record-on-boat: %s\n' "$*" >&3; }

ticket="" pr="" slug="" out="" pin_ref="" place=""
while [ $# -gt 0 ]; do
    [ $# -ge 2 ] && [ -n "$2" ] || usage
    case "$1" in
        --ticket) ticket="$2" ;;
        --pr) pr="$2" ;;
        --slug) slug="$2" ;;
        --out) out="$2" ;;
        --pin-ref) pin_ref="$2" ;;
        --place) place="$2" ;;
        *) usage ;;
    esac
    shift 2
done
[[ $ticket =~ ^[A-Z][A-Z0-9]*-[0-9]+$ ]] && [[ $pr =~ ^[1-9][0-9]*$ ]] && [[ $slug =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] && [ -n "$out" ] || usage
[ -z "$pin_ref" ] || [[ $pin_ref =~ ^[A-Za-z0-9._/@^~-]+$ ]] || usage
case "$out" in /*) ;; *) out="$PWD/$out" ;; esac
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(git -C "$HERE" rev-parse --show-toplevel 2>/dev/null)" || refuse "toolchain-not-main scripts/evidence/record-on-boat.sh"
if [ -z "$place" ]; then
    place=boat
    if [ -f "$ROOT/scripts/lib/vm-places.sh" ]; then
        kinds="$(bash "$ROOT/scripts/lib/vm-places.sh" list </dev/null)"
        case $? in
            0) place="$(grep -m1 -xE 'boat|instabox' <<<"$kinds")" || refuse "no-place-set" ;;
            3) ;;
            *) refuse "places-unreadable" ;;
        esac
    fi
fi
case "$place" in boat) service=Boat banner=BOAT ;; instabox) service=InstaBox banner=INSTABOX ;; *) usage ;; esac
for t in gh "$place" jq git node; do command -v "$t" >/dev/null 2>&1 || refuse "tool-missing $t"; done
[ ! -e "$out" ] || [ -z "$(ls -A "$out" 2>/dev/null)" ] || refuse "unsafe-out-dir"
mkdir -p "$out" && mkdir "$out/stage" || refuse "scratch-unavailable"

view="$(gh pr view "$pr" --repo "$slug" --json number,url,state,isCrossRepository,baseRefOid,headRefOid,mergeCommit,title,headRefName)" || refuse "pr-metadata-unavailable"
jq -e '{number, url, state, isCrossRepository, baseRefOid, headRefOid, mergeCommit, title}' <<<"$view" >"$out/stage/pr.json" || refuse "pr-metadata-unavailable"
base="$(jq -er '.baseRefOid | select(test("^[0-9a-f]{40}$"))' "$out/stage/pr.json")" || refuse "pr-metadata-unavailable"
head="$(jq -er '.headRefOid | select(test("^[0-9a-f]{40}$"))' "$out/stage/pr.json")" || refuse "pr-metadata-unavailable"
[ "$(jq -r .isCrossRepository "$out/stage/pr.json")" = false ] || refuse "fork-pr"
state="$(jq -er .state "$out/stage/pr.json")" || refuse "pr-metadata-unavailable"
case "$state" in OPEN | MERGED) ;; CLOSED) refuse "pr-closed" ;; *) refuse "pr-metadata-unavailable" ;; esac

default_pin=refs/remotes/origin/main
pin="${pin_ref:-$default_pin}"
main="$(git -C "$ROOT" rev-parse -q --verify "$pin^{commit}")" || refuse "toolchain-not-main $pin"
upstream="$(git -C "$ROOT" rev-parse -q --verify "$default_pin^{commit}")" || refuse "toolchain-not-main $default_pin"

listed="$(bash "$ROOT/scripts/vm/google/google-pool.sh" never-boat </dev/null)" && [[ "$listed" =~ ^[0-9]+($'\n'[0-9]+)*$ ]] || refuse "never-boat the-list-cannot-be-read"
count="$(gh api "repos/$slug/pulls/$pr" | jq -er '.commits | numbers')" || refuse "pr-metadata-unavailable"
commits="$(gh api --paginate "repos/$slug/pulls/$pr/commits?per_page=100" | jq -es 'add | arrays')" || refuse "pr-metadata-unavailable"
texts="$(jq -er '.headRefName, .title' <<<"$view" && jq -r '.[].commit.message | split("\n")[0]' <<<"$commits")" || refuse "pr-metadata-unavailable"
grep -qiE '(^|[^[:alnum:]])himmel-[0-9]+' <<<"$texts" || refuse "never-boat the-ticket-cannot-be-told"
jq -e --arg h "$head" --argjson n "$count" 'length == $n and any(.[]; .sha == $h)' <<<"$commits" >/dev/null || refuse "never-boat the-ticket-cannot-be-told"
pinned="$(git -C "$ROOT" log --format=%s "$upstream..$main")" || refuse "never-boat the-ticket-cannot-be-told"
numbers="$(printf '%s\n%s\n%s\n' "$texts" "$pinned" "$ticket" | tr -c '0-9' '\n' | sed -n 's/^0*\([0-9]\)/\1/p')" || refuse "never-boat the-ticket-cannot-be-told"
listed="$(printf '%s\n' "$listed" | sed 's/^0*\([0-9]\)/\1/')" || refuse "never-boat the-list-cannot-be-read"
hits="$(grep -cxF -e "$listed" <<<"$numbers")"
[ "$hits" = 0 ] || refuse "never-boat this-change-may-not-go-there"

number="$(od -An -tx1 -N16 /dev/urandom | tr -d ' \n')" && [[ $number =~ ^[0-9a-f]{32}$ ]] || refuse "scratch-unavailable"
data_sha="$(sha256sum <"$out/stage/pr.json" | cut -c1-64)"
record=(--ticket "$ticket" --pr "$pr" --slug "$slug" --base "$base" --head "$head" --main "$main" --number "$number" --data-sha "$data_sha")
[ -z "$pin_ref" ] || record+=(--pin)
[ "$place" = boat ] || record+=(--place "$place")
script="$(node "$HERE/compose.mjs" boat-command "${record[@]}" --script)" && command_text="$(node "$HERE/compose.mjs" boat-command "${record[@]}")" || refuse "command-unbuildable"
size="$(printf '%s' "$command_text" | wc -c)"
[ "$size" -le "$LIMIT" ] || refuse "command-too-long $size"

scan=(--pool record-scan --payload "$out/stage")
if ! git -C "$ROOT" merge-base --is-ancestor "$main" "$default_pin" 2>/dev/null; then
    common="$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir)" &&
        git clone -q --bare --shared "$common" "$out/bundle.git" &&
        git -C "$out/bundle.git" update-ref refs/himmel-record/pin "$main" &&
        git -C "$out/bundle.git" bundle create -q "$out/stage/pin.bundle" refs/himmel-record/pin --not "$upstream" ||
        refuse "scratch-unavailable"
    rm -rf "$out/bundle.git"
    scan+=(--commits "$upstream..$main")
fi
why="$(cd "$ROOT" && bash scripts/vm/boat/boat-pool.sh scan "${scan[@]}" -- "$command_text" 2>&1 </dev/null)" || refuse "scan-refused ${why##*$'\n'}"

pool="ev-${number:0:12}"
if [ "$place" = boat ]; then
    id="$(bash "$ROOT/scripts/vm/boat/boat-pool.sh" acquire --billed --no-watch --pool "$pool" --max-sandboxes 1 --max-starts-per-day 1 --idle-ttl-secs "$LIFE")" || refuse "no-sandbox-available"
    delete=(bash "$ROOT/scripts/vm/boat/boat-pool.sh" drain --pool "$pool")
else
    used_up() { local why; why="$(jq -L "$HERE" -er 'include "instabox-usage"; used_up' <<<"$1" 2>>"$out/create.log")" && say "InstaBox: $why"; }
    insta_start() {
        local entry max name usage why created id org=()
        entry="$(bash "$ROOT/scripts/lib/vm-places.sh" entry instabox </dev/null)" || entry="{}"
        max="$(jq .maxCredit <<<"$entry")"
        ! name="$(jq -er .org <<<"$entry")" || org=(--org "$name")
        usage="$(instabox usage ${org[@]+"${org[@]}"} --json </dev/null)" || usage=""
        ! used_up "$usage" || refuse "no-sandbox-available"
        why="$(jq -L "$HERE" -sr --argjson max "${max:-null}" 'include "instabox-usage";
            if length == 1 then .[0] else null end | money_refused($max)' <<<"$usage")" || why="its usage answer cannot be read"
        [ -z "$why" ] || { say "InstaBox: $why"; refuse "no-sandbox-available"; }
        jq -e '.cost | .overageUSD - (.creditsUsedUSD // 0) < 0.005
            and (.starts | .enforced == true and (.extraStarts == "fail" or .extraStarts == "pay") and .nextStartUSD == 0
                and ((has("extraDayCapUSD") | not)
                    or all(.extraDayUSD, .extraDayCapUSD; type == "number") and .extraDayUSD <= .extraDayCapUSD))' <<<"$usage" >/dev/null ||
            { say "InstaBox: the next start is not free, overage is unpaid, or it cannot be read"; refuse "no-sandbox-available"; }
        { created="$(instabox create --name "$pool" ${org[@]+"${org[@]}"} --template "$INSTABOX_TEMPLATE" --delete-after "$(((LIFE + 300) / 60))m" --no-vault --secrets none --fail-fast --ready-timeout 5m --meta runner=himmel-record --json </dev/null 2>"$out/create.log")" && id="$(jq -er .id <<<"$created")"; } || {
            say "no sandbox id came back. If one was made, it is named $pool; to delete it: instabox rm $pool --yes"
            ! grep -q '^instabox: error rate_limited' "$out/create.log" || { usage="$(instabox usage ${org[@]+"${org[@]}"} --json </dev/null 2>>"$out/create.log")" && used_up "$usage"; } || used_up "$created"
            refuse "no-sandbox-available"
        }
        printf '%s\n' "$id"
    }
    # shellcheck source=../lib/prim.sh
    . "$ROOT/scripts/lib/prim.sh" || refuse "toolchain-not-main scripts/lib/prim.sh"
    (umask 077 && mkdir -p "$HOME/.himmel/vm/boat-pool")
    id="$(with_lock "$HOME/.himmel/vm/boat-pool/instabox.lock" insta_start)" || exit 2
    delete=(instabox rm "$id" --yes)
fi
[[ $id =~ ^[A-Za-z0-9_-]+$ ]] || refuse "no-sandbox-available"
ends="$(date -u -d "+$((LIFE + 300)) seconds" +%FT%TZ)" # gnu-ok: the station is Linux
done_ok=0
stays() {
    [ "$done_ok" = 1 ] || say "the sandbox $id stays. Its life ends about $ends, and $service's record of the run ends with it. To delete it sooner: ${delete[*]}"
}
trap stays EXIT
trap 'exit 130' HUP INT
trap 'exit 143' TERM

pins="$ROOT/scripts/vm/ci-runner/check25-tools.sh"
gl_version="$(sed -n 's/^GITLEAKS_VERSION=//p' "$pins")" && [[ $gl_version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] &&
    gl_sha="$(sed -n 's/^GITLEAKS_SHA256=//p' "$pins")" && [[ $gl_sha =~ ^[0-9a-f]{64}$ ]] || refuse "scanner-pin-unreadable"
image="$ROOT/.github/ci-image/Dockerfile"
sf_version="$(sed -n 's/^ARG SHFMT_VERSION=//p' "$image")" && [[ $sf_version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] &&
    sf_sha="$(sed -n 's/^ARG SHFMT_SHA256=//p' "$image")" && [[ $sf_sha =~ ^[0-9a-f]{64}$ ]] || refuse "tool-pin-unreadable shfmt"
packages=""
[ "$place" = boat ] || packages="! mountpoint -q /proc/sys/kernel/random/boot_id || sudo umount /proc/sys/kernel/random/boot_id
sudo apt-get -qq update >/dev/null
sudo env DEBIAN_FRONTEND=noninteractive apt-get -qq -y install --no-install-recommends bubblewrap ffmpeg >/dev/null"
setup="set -e
$packages
rm -rf $BOX/repo $BOX/out $BOX/tool
mkdir -p $BOX/tool
curl -fsSL -o $BOX/tool/gitleaks.tgz https://github.com/gitleaks/gitleaks/releases/download/v$gl_version/gitleaks_${gl_version}_linux_x64.tar.gz
echo '$gl_sha  $BOX/tool/gitleaks.tgz' | sha256sum -c --quiet
tar -xzf $BOX/tool/gitleaks.tgz -C $BOX/tool gitleaks
sudo install -m 0755 $BOX/tool/gitleaks /usr/local/bin/gitleaks
curl -fsSL -o $BOX/tool/shfmt https://github.com/mvdan/sh/releases/download/v$sf_version/shfmt_v${sf_version}_linux_amd64
echo '$sf_sha  $BOX/tool/shfmt' | sha256sum -c --quiet
sudo install -m 0755 $BOX/tool/shfmt /usr/local/bin/shfmt
git init -q $BOX/repo
cd $BOX/repo
git remote add origin https://github.com/$slug
git fetch -q --no-tags origin $base $head $upstream
if [ -f ../in/pin.bundle ]; then git fetch -q ../in/pin.bundle refs/himmel-record/pin; fi
git checkout -q --detach $main
git update-ref refs/remotes/origin/main $main
mkdir -p ../out"
IFS= read -r -d '' go_setup <<'SH' || true
use='(^|[^A-Za-z0-9_./-])go (-C |build|env|fmt|generate|get|install|list|mod|run|test|tool|version|vet)|(command -v|type -P|which) go($|[^A-Za-z0-9_-])|check-go-'
names="$(git diff --name-only $base...$head)"
code="$(git show $head:$driver 2>/dev/null | grep -v '^[[:space:]]*#' || true)"
if grep -qE '(\.go|(^|/)go\.(mod|sum))$|^(core|controlplane)/' <<<"$names" || grep -qE "$use" <<<"$code"; then
    v="$(for ref in $base $head; do git ls-tree -r --name-only $ref | { grep -E '(^|/)go\.mod$' | grep -vE 'testdata|fixtures' || true; } | while read -r f; do git show "$ref:$f"; done; done | sed -n 's/^go \([0-9][0-9.]*\)[[:space:]]*$/\1/p' | sort -V | tail -n 1)"
    if [ -n "$v" ]; then
        [[ $v =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || v="$v.0"
        name="go$v.linux-amd64.tar.gz"
        curl -fsSL --retry 3 -o ../tool/go.json 'https://go.dev/dl/?mode=json&include=all'
        sum="$(jq -r --arg n "$name" '[.[].files[] | select(.filename == $n) | .sha256][0] // ""' ../tool/go.json)"
        [[ $sum =~ ^[0-9a-f]{64}$ ]]
        curl -fsSL --retry 3 -o "../tool/$name" "https://go.dev/dl/$name"
        echo "$sum  ../tool/$name" | sha256sum -c --quiet
        sudo rm -rf /usr/local/go /opt/offbox-go
        sudo mkdir -p /opt/offbox-go/mod
        sudo tar -xzf "../tool/$name" --no-same-owner -C /usr/local
        { sed '/^GOTOOLCHAIN=/d' /usr/local/go/go.env; printf '\nGOMODCACHE=/opt/offbox-go/mod\nGOTOOLCHAIN=local\n'; } >../tool/go.env
        sudo cp ../tool/go.env /usr/local/go/go.env
        sudo ln -sfn /usr/local/go/bin/go /usr/local/bin/go
        sudo ln -sfn /usr/local/go/bin/gofmt /usr/local/bin/gofmt
        found="$(cd / && go env GOVERSION || true) with GOTOOLCHAIN $(cd / && go env GOTOOLCHAIN || true)"
        [ "$found" = "go$v with GOTOOLCHAIN local" ] || { echo "go-setup: wanted go$v with GOTOOLCHAIN local, found $found at $(command -v go || true)" >&2; exit 1; }
        for ref in $base $head; do
            for f in $(git ls-tree -r --name-only $ref | { grep -E '(^|/)go\.sum$' | grep -vE 'testdata|fixtures' || true; }); do
                d="$PWD/../tool/gomod"
                sudo rm -rf "$d"
                mkdir "$d"
                git show "$ref:$f" >"$d/go.sum"
                git show "$ref:${f%.sum}.mod" >"$d/go.mod"
                cp "$d/go.sum" "$d/go.sum.before"
                (cd "$d" && sudo env HOME="$d" GOFLAGS=-mod=mod /usr/local/bin/go mod download && cmp go.sum go.sum.before)
                sudo rm -rf "$d"
            done
        done
        go version
    fi
fi
SH
driver="$(printf '%s' "$ticket" | tr '[:upper:]' '[:lower:]')"
setup="$setup
base=$base head=$head driver=scripts/evidence/drivers/${driver%-*}/${driver##*-}.sh
$go_setup"
if [ "$place" = boat ]; then
    push() { boat push "$id" "$out/stage" --to "$BOX/in"; }
    run_on() { boat exec "$id" --json --timeout "${2:-600}" -- bash -c "$1"; }
    info() { boat info "$id" --json; }
    history() { boat history "$id" --mode sync,detached --limit 100 --json; }
    id_key=commandId
    output() { boat history "$id" "$1" --json; }
    fetch() { boat scp -r "$id:$BOX/out" "$out/fetch"; }
else
    push() { instabox exec "$id" --stdin=false -- mkdir -p "$BOX" && instabox push "$id" "$out/stage" "$BOX/in" --all; }
    run_on() { instabox exec "$id" --stdin=false --json --timeout 600 -- bash -c "$1"; }
    info() { instabox get "$id" --json; }
    history() { instabox history "$id" --limit 200 --json; }
    id_key=id
    output() { instabox output "$id" "$1" --json; }
    fetch() { instabox pull "$id" "$BOX/out" "$out/fetch"; }
fi
push </dev/null >"$out/push.log" 2>&1 || refuse "sandbox-failed push"
run_on "$setup" </dev/null >"$out/setup.json" 2>"$out/setup.err" && [ "$(jq -r .exitCode "$out/setup.json" 2>/dev/null)" = 0 ] || {
    jq -r '.stderr // empty' "$out/setup.json" 2>/dev/null | grep '^go-setup: ' >&2
    refuse "sandbox-failed setup"
}
jq -r '.stdout // empty' "$out/setup.json" 2>/dev/null | grep '^go version ' >&2

run_on "$script" 1200 </dev/null >"$out/exec.json" 2>"$out/exec.err" || say "the recording command did not end well; asking $service"
said="$(jq -rs 'select(last.exitCode != 0) | map(if .type == "stderr" then .data else .stderr // "" end) | add // ""' "$out/exec.json" 2>/dev/null | tr -d '\000-\010\013-\037\177')"
reason="$(sed -n 's/^EVIDENCE-REFUSED \([a-z].*\)$/\1/p' <<<"$said" | sed -n 1p)"
if [ -n "$reason" ]; then
    grep '^record: claim line read: ' <<<"$said" >&2
    refuse "$reason"
fi

info </dev/null >"$out/info.json" || refuse "boat-unproven no-sandbox-record"
for _ in {1..12}; do
    history </dev/null >"$out/history.json" || refuse "boat-unproven no-command-record"
    jq -e --arg c "$command_text" 'any(.commands[]; .command == $c and .status == "running")' "$out/history.json" >/dev/null || break
    sleep 5
done
command_id="$(jq -r --arg c "$command_text" --arg k "$id_key" '[.commands[] | select(.command == $c)][0][$k] // empty' "$out/history.json")" && [[ $command_id =~ ^[A-Za-z0-9_-]+$ ]] || refuse "boat-unproven no-command-record"
output "$command_id" </dev/null >"$out/output.json" || refuse "boat-unproven no-output"
jq -n --slurpfile s "$out/info.json" --slurpfile h "$out/history.json" --slurpfile o "$out/output.json" '{sandbox: $s[0], history: $h[0], output: $o[0]}' >"$out/boat.json.unchecked" || refuse "boat-unproven no-output"

fetch </dev/null >"$out/scp.log" 2>&1 || refuse "sandbox-failed fetch"
for n in before after mutant; do
    [ ! -d "$out/fetch/$n" ] || mv "$out/fetch/$n" "$out/$n" || refuse "scratch-unavailable"
done
node "$HERE/compose.mjs" boat-check "${record[@]}" --boat-record "$out/boat.json.unchecked" --dir "$out" || refuse "boat-unproven the-record-does-not-fit"
mv "$out/boat.json.unchecked" "$out/boat.json" && mv "$out/stage/pr.json" "$out/pr.json" || refuse "scratch-unavailable"
rm -rf "$out/fetch" "$out/stage"

"${delete[@]}" </dev/null >&2 || { say "the record is kept, but the sandbox could not be deleted"; exit 1; }
done_ok=1
printf 'EVIDENCE-RECORDED-ON-%s base=%s head=%s out=%s\n' "$banner" "$base" "$head" "$out"
