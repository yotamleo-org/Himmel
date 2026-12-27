#!/usr/bin/env bash
# record-on-boat.sh - records both sides of a pull request (not a closed one) on a rented Boat machine and keeps Boat's own record of the command.
#   record-on-boat.sh --ticket <KEY> --pr <N> --slug <owner/name> --out <dir> [--pin-ref <ref>]
# standalone-cli: operator — run by hand where gh works, to record a pull request's proof on a rented Boat machine
# shellcheck disable=SC2015,SC2016
set -uo pipefail
export LC_ALL=C BOAT_NO_UPDATE=1

BOX=himmel-rec
LIMIT=4096
LIFE=1800

refuse() { printf 'EVIDENCE-REFUSED %s\n' "$1" >&2; exit 2; }
usage() { printf 'usage: record-on-boat.sh --ticket <KEY> --pr <N> --slug <owner/name> --out <dir> [--pin-ref <ref>]\n' >&2; exit 2; }
say() { printf 'record-on-boat: %s\n' "$*" >&2; }

ticket="" pr="" slug="" out="" pin_ref=""
while [ $# -gt 0 ]; do
    [ $# -ge 2 ] && [ -n "$2" ] || usage
    case "$1" in
        --ticket) ticket="$2" ;;
        --pr) pr="$2" ;;
        --slug) slug="$2" ;;
        --out) out="$2" ;;
        --pin-ref) pin_ref="$2" ;;
        *) usage ;;
    esac
    shift 2
done
[[ $ticket =~ ^[A-Z][A-Z0-9]*-[0-9]+$ ]] && [[ $pr =~ ^[1-9][0-9]*$ ]] && [[ $slug =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] && [ -n "$out" ] || usage
[ -z "$pin_ref" ] || [[ $pin_ref =~ ^[A-Za-z0-9._/@^~-]+$ ]] || usage
case "$out" in /*) ;; *) out="$PWD/$out" ;; esac
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(git -C "$HERE" rev-parse --show-toplevel 2>/dev/null)" || refuse "toolchain-not-main scripts/evidence/record-on-boat.sh"
for t in gh boat jq git node; do command -v "$t" >/dev/null 2>&1 || refuse "tool-missing $t"; done
[ ! -e "$out" ] || [ -z "$(ls -A "$out" 2>/dev/null)" ] || refuse "unsafe-out-dir"
mkdir -p "$out/stage" || refuse "scratch-unavailable"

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
script="$(node "$HERE/compose.mjs" boat-command "${record[@]}" --script)" && command_text="$(node "$HERE/compose.mjs" boat-command "${record[@]}")" || refuse "command-unbuildable"
size="$(printf '%s' "$command_text" | wc -c)"
[ "$size" -le "$LIMIT" ] || refuse "command-too-long $size"

if ! git -C "$ROOT" merge-base --is-ancestor "$main" "$default_pin" 2>/dev/null; then
    common="$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir)" &&
        git clone -q --bare --shared "$common" "$out/bundle.git" &&
        git -C "$out/bundle.git" update-ref refs/himmel-record/pin "$main" &&
        git -C "$out/bundle.git" bundle create -q "$out/stage/pin.bundle" refs/himmel-record/pin --not "$upstream" ||
        refuse "scratch-unavailable"
    rm -rf "$out/bundle.git"
fi

pool="ev-${number:0:12}"
id="$(bash "$ROOT/scripts/vm/boat/boat-pool.sh" acquire --billed --no-watch --pool "$pool" --max-sandboxes 1 --max-starts-per-day 1 --idle-ttl-secs "$LIFE")" || refuse "no-sandbox-available"
[[ $id =~ ^[A-Za-z0-9_-]+$ ]] || refuse "no-sandbox-available"
ends="$(date -u -d "+$((LIFE + 300)) seconds" +%FT%TZ)" # gnu-ok: the station is Linux
done_ok=0
stays() {
    [ "$done_ok" = 1 ] || say "the sandbox $id stays. Its life ends about $ends, and Boat's record of the run ends with it. To delete it sooner: bash scripts/vm/boat/boat-pool.sh drain --pool $pool"
}
trap stays EXIT
trap 'exit 130' HUP INT
trap 'exit 143' TERM

pins="$ROOT/scripts/vm/ci-runner/check25-tools.sh"
gl_version="$(sed -n 's/^GITLEAKS_VERSION=//p' "$pins")" && [[ $gl_version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] &&
    gl_sha="$(sed -n 's/^GITLEAKS_SHA256=//p' "$pins")" && [[ $gl_sha =~ ^[0-9a-f]{64}$ ]] || refuse "scanner-pin-unreadable"
setup="set -e
rm -rf $BOX/repo $BOX/out $BOX/tool
mkdir -p $BOX/tool
curl -fsSL -o $BOX/tool/gitleaks.tgz https://github.com/gitleaks/gitleaks/releases/download/v$gl_version/gitleaks_${gl_version}_linux_x64.tar.gz
echo '$gl_sha  $BOX/tool/gitleaks.tgz' | sha256sum -c --quiet
tar -xzf $BOX/tool/gitleaks.tgz -C $BOX/tool gitleaks
sudo install -m 0755 $BOX/tool/gitleaks /usr/local/bin/gitleaks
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
        { grep -v '^GOTOOLCHAIN=' /usr/local/go/go.env; printf '\nGOMODCACHE=/opt/offbox-go/mod\nGOTOOLCHAIN=local\n'; } >../tool/go.env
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
boat push "$id" "$out/stage" --to "$BOX/in" </dev/null >"$out/push.log" 2>&1 || refuse "sandbox-failed push"
boat exec "$id" --json --timeout 600 -- bash -c "$setup" </dev/null >"$out/setup.json" 2>&1 && [ "$(jq -r .exitCode "$out/setup.json" 2>/dev/null)" = 0 ] || {
    jq -r '.stderr // empty' "$out/setup.json" 2>/dev/null | grep '^go-setup: ' >&2
    refuse "sandbox-failed setup"
}
jq -r '.stdout // empty' "$out/setup.json" 2>/dev/null | grep '^go version ' >&2

boat exec "$id" --json --timeout 600 -- bash -c "$script" </dev/null >"$out/exec.json" 2>&1 || say "the recording command did not end well; asking Boat"
reason="$(jq -r '.stderr // empty' "$out/exec.json" 2>/dev/null | sed -n 's/^EVIDENCE-REFUSED \(tool-[a-z-]* [a-z0-9]*\)$/\1/p' | sed -n 1p)"
[ -z "$reason" ] || refuse "$reason"

boat info "$id" --json </dev/null >"$out/info.json" || refuse "boat-unproven no-sandbox-record"
boat history "$id" --mode sync,detached --limit 100 --json </dev/null >"$out/history.json" || refuse "boat-unproven no-command-record"
command_id="$(jq -r --arg c "$command_text" '[.commands[] | select(.command == $c)][0].commandId // empty' "$out/history.json")" && [[ $command_id =~ ^[A-Za-z0-9_-]+$ ]] || refuse "boat-unproven no-command-record"
boat history "$id" "$command_id" --json </dev/null >"$out/output.json" || refuse "boat-unproven no-output"
jq -n --slurpfile s "$out/info.json" --slurpfile h "$out/history.json" --slurpfile o "$out/output.json" '{sandbox: $s[0], history: $h[0], output: $o[0]}' >"$out/boat.json.unchecked" || refuse "boat-unproven no-output"

boat scp -r "$id:$BOX/out" "$out/fetch" </dev/null >"$out/scp.log" 2>&1 || refuse "sandbox-failed fetch"
for n in before after mutant; do
    [ ! -d "$out/fetch/$n" ] || mv "$out/fetch/$n" "$out/$n" || refuse "scratch-unavailable"
done
node "$HERE/compose.mjs" boat-check "${record[@]}" --boat-record "$out/boat.json.unchecked" --dir "$out" || refuse "boat-unproven the-record-does-not-fit"
mv "$out/boat.json.unchecked" "$out/boat.json" && mv "$out/stage/pr.json" "$out/pr.json" || refuse "scratch-unavailable"
rm -rf "$out/fetch" "$out/stage"

bash "$ROOT/scripts/vm/boat/boat-pool.sh" drain --pool "$pool" >&2 || { say "the record is kept, but the sandbox could not be deleted"; exit 1; }
done_ok=1
printf 'EVIDENCE-RECORDED-ON-BOAT base=%s head=%s out=%s\n' "$base" "$head" "$out"
