#!/usr/bin/env bash
# Promise: record-on-boat.sh starts one recording command on a sandbox of its own, deletes the sandbox only after Boat's record and the fetched files agree, and takes none for a change that may not go to Boat or that the pool's scan refuses.
# Layer: shell CLI over a fixture repo with stand-ins for boat, gh, the sandbox pool and the never-to-Boat list; nothing reaches a sandbox and no proof script starts.
# Nearest test: test-compose.sh judges Boat's record when a bundle is built; it never takes, asks or deletes a sandbox.
# shellcheck disable=SC2015,SC2016
set -uo pipefail
[ "$(uname -s)" = Linux ] || { echo "$(basename "$0"): Linux-only" >&2; exit 2; }

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
P=0
FAILN=0
pass() { P=$((P + 1)); printf 'ok - %s\n' "$1"; }
bad() { FAILN=$((FAILN + 1)); printf 'FAIL - %s\n' "$1" >&2; }

# shellcheck source=../lib/himmel-tmp.sh
. "$ROOT/scripts/lib/himmel-tmp.sh"
SUITE="$(himmel_tmp_mkdir test-record-on-boat)" || { echo "FAIL - no disk-backed scratch" >&2; exit 1; }
trap 'rm -rf "$SUITE"' EXIT
SUITE="$(cd "$SUITE" && pwd -P)"
export TMPDIR="$SUITE" HOME="$SUITE/home" SUITE
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
mkdir -p "$HOME" "$SUITE/bin"

FIX="$SUITE/fixture"
fg() { git -C "$FIX" -c user.name=t -c user.email=t@t.invalid "$@"; }
mkdir -p "$FIX/scripts/evidence/drivers/test" "$FIX/scripts/vm/boat" "$FIX/scripts/vm/google"
git -C "$FIX" init -q -b main
for p in scripts/evidence/record-on-boat.sh scripts/evidence/compose.mjs scripts/evidence/instabox-usage.jq; do
    [ -f "$ROOT/$p" ] && cp "$ROOT/$p" "$FIX/$p"
done
cat > "$FIX/scripts/vm/boat/boat-pool.sh" <<'SH'
#!/usr/bin/env bash
printf 'pool %s\n' "${*//$'\n'/ }" >> "$SUITE/calls"
case "$1" in
    acquire) echo bx_t1 ;;
    scan) rc="$(cat "$SUITE/scan")"; [ "$rc" = 0 ] || printf 'boat-pool: the reason\n' >&2; exit "$rc" ;;
    drain) echo drained ;;
esac
SH
GL_SHA="$(printf 'a%.0s' $(seq 64))"
mkdir -p "$FIX/scripts/vm/ci-runner"
printf 'GITLEAKS_VERSION=9.9.9\nGITLEAKS_SHA256=%s\nNODE_VERSION=7.7.7\nNODE_SHA256=%s\nBUN_VERSION=8.8.8\nBUN_SHA256=%s\n' "$GL_SHA" "$GL_SHA" "$GL_SHA" > "$FIX/scripts/vm/ci-runner/check25-tools.sh"
SF_SHA="$(printf 'b%.0s' $(seq 64))"
mkdir -p "$FIX/.github/ci-image"
printf 'ARG SHFMT_VERSION=6.6.6\nARG SHFMT_SHA256=%s\n' "$SF_SHA" > "$FIX/.github/ci-image/Dockerfile"
cat > "$FIX/scripts/vm/google/google-pool.sh" <<'SH'
#!/usr/bin/env bash
[ "$*" = never-boat ] && [ -f "$HOME/never-boat" ] && exec cat "$HOME/never-boat"
exit 125
SH
printf 'v1\n' > "$FIX/app.txt"
mkdir -p "$FIX/scripts/lib"
cp "$ROOT/scripts/lib/prim.sh" "$FIX/scripts/lib/"
printf '%s\n' 'case "$*" in "entry instabox") cat "$SUITE/entry" ;; *) exit 3 ;; esac' > "$FIX/scripts/lib/vm-places.sh"
mkdir -p "$FIX/core"
printf 'module fixture\n\ngo 1.99.0\n' > "$FIX/core/go.mod"
fg add -A && fg commit -q -m base
BASE40="$(fg rev-parse HEAD)"
fg update-ref refs/remotes/origin/main "$BASE40"
fg checkout -q -b feat/fixture
printf '#!/usr/bin/env bash\n# evidence: fixture\n# not-shown: nothing else\n# mutate: app.txt::v2\necho fixture\n' > "$FIX/scripts/evidence/drivers/test/1.sh"
printf 'v2\n' > "$FIX/app.txt"
fg add -A && fg commit -q -m change
HEAD40="$(fg rev-parse HEAD)"

cat > "$SUITE/bin/gh" <<'SH'
#!/usr/bin/env bash
args="$*" slug=""
while [ $# -gt 0 ]; do
    case "$1" in --repo) slug="$2"; shift ;; esac
    shift
done
total="$(cat "$SUITE/total")"
list() {
    jq -cn --argjson a "$1" --argjson b "$2" --argjson t "$total" --arg h "$(cat "$SUITE/last")" --arg s "$(cat "$SUITE/subject")" \
        '[range($a; ([$b, $t] | min) + 1) | if . == $t then {sha: $h, commit: {message: ($s + "\n\nbody")}} else {sha: ("0" * 40), commit: {message: "chore: step"}} end]'
}
case "$args" in
    "pr view "*)
        echo gh >> "$SUITE/ghcalls"
        printf '{"number":7,"url":"https://github.com/%s/pull/7","state":"%s","isCrossRepository":%s,"baseRefOid":"%s","headRefOid":"%s","mergeCommit":null,"headRefName":"%s","title":"%s","commits":%s}\n' \
            "$slug" "$(cat "$SUITE/state")" "$(cat "$SUITE/fork")" "$(cat "$SUITE/base")" "$(cat "$SUITE/head")" "$(cat "$SUITE/branch")" "$(cat "$SUITE/title")" \
            "$(list 1 100 | jq -c 'map({oid: .sha, messageHeadline: (.commit.message | split("\n")[0])})')" ;;
    "api repos/"*"/pulls/7") printf '{"commits":%s}\n' "$(cat "$SUITE/count" 2>/dev/null || echo "$total")" ;;
    "api --paginate repos/"*"/pulls/7/commits?per_page=100")
        for ((from = 1; from <= total; from += 100)); do list "$from" "$((from + 99))"; done ;;
    *) exit 1 ;;
esac
SH
cat > "$SUITE/bin/boat" <<'SH'
#!/usr/bin/env bash
mode="$(cat "$SUITE/mode")"
verb="$1"; shift
ended() {
    if [ "$limit" -le 600 ]; then jq -cn --argjson rc "$1" --arg e "${2:-}" '{exitCode: $rc, stderr: $e}'; return; fi
    jq -cn --argjson rc "$1" --arg e "${2:-}" '{processId: 5, type: "attached"}, ($e | scan("(?s).{1,20}") | {type: "stderr", data: .}), {exitCode: $rc, status: "exited", type: "exit"}'
}
case "$verb" in
    push) echo push >> "$SUITE/calls" ;;
    exec)
        limit="$4"
        for a; do last="$a"; done
        case "$last" in
            *': himmel-record '*)
                echo run >> "$SUITE/calls"
                echo "$limit" > "$SUITE/limit"
                printf '%s' "$last" > "$SUITE/command"
                q="'\\''"
                : > "$SUITE/stored"
                [ "$#" != 8 ] || [ "$6 $7" != "bash -c" ] || printf "bash -c '%s'" "${last//\'/$q}" > "$SUITE/stored"
                [ "$mode" != tool ] || { ended 2 $'noise\nEVIDENCE-REFUSED tool-checksum bun\n'; exit 1; }
                if [ "$mode" = stop ]; then kill -TERM "$PPID"; exit 1; fi
                rm -rf "$SUITE/remote"
                : > "$SUITE/out"
                for n in before after mutant; do
                    d="$SUITE/remote/$n"
                    mkdir -p "$d/frames"
                    for f in transcript.txt screenshot.png recording.mp4 final.txt frames/00000.txt; do printf '%s\n' "$n" > "$d/$f"; done
                    h="$(sha256sum < "$d/final.txt" | cut -c1-64)"
                    mp4="\"$h\""; [ "$mode $n" != 'nullmedia after' ] || mp4=null
                    printf '{"side":"%s","files":{"transcript.txt":"%s","screenshot.png":"%s","recording.mp4":%s},"text_hashes":{"final.txt":"%s","frames":{"00000.txt":"%s"}}}\n' "$n" "$h" "$h" "$mp4" "$h" "$h" > "$d/side.json"
                    printf '%s 0 %s\n' "$n" "$(sha256sum < "$d/side.json" | cut -c1-64)" >> "$SUITE/out"
                done
                [ "$mode" != sum ] || printf 'x\n' >> "$SUITE/remote/after/side.json"
                [ "$mode" != media ] || printf 'x\n' >> "$SUITE/remote/after/recording.mp4"
                [ "$mode" != nomutant ] || rm -rf "$SUITE/remote/mutant"
                [ "$mode" != rc ] || { ended 1; exit 1; }
                [ "$mode" != claim ] || { ended 1 $'EVIDENCE-RECORDED side=before claim=fails\nEVIDENCE-REFUSED claim-mismatch side=after exit=1\nrecord: claim line read: fixture\e last line\nnoise\n'; exit 1; }
                ended 0 ;;
            *) echo setup >> "$SUITE/calls"; printf '%s' "$last" > "$SUITE/setup";printf '{"exitCode":0}\n' ;;
        esac ;;
    info) echo ask >> "$SUITE/calls"; printf '{"sandbox":{"id":"bx_t1","state":"idle"}}\n' ;;
    history)
        echo ask >> "$SUITE/calls"
        [ "$mode" != norecord ] || { echo 'not found (404)' >&2; exit 1; }
        rc=0; [ "$mode" != rc ] || rc=1
        case "${2:-}" in
            cmd_*) jq -cn --rawfile d "$SUITE/out" '{commandId: "cmd_t1", data: $d, done: true, offset: 0, nextOffset: ($d | length), size: ($d | length), stream: "stdout"}' ;;
            *) jq -cn --rawfile c "$SUITE/stored" --argjson rc "$rc" '{commands: [{commandId: "cmd_t1", sandboxId: "bx_t1", status: "exited", startedAt: "2026-12-25T10:00:00Z", finishedAt: "2026-12-25T10:01:00Z", exitCode: $rc,outputTruncated: false, command: $c}]}' |
                if [ "$mode" = late ] && [ "$(grep -c '^ask' "$SUITE/calls")" -lt 5 ] || [ "$mode" = never ]; then jq -c '.commands[0] |= (.status = "running" | .exitCode = null | .finishedAt = null)'; else cat; fi ;;
        esac ;;
    scp)
        echo fetch >> "$SUITE/calls"
        for a; do last="$a"; done
        cp -r "$SUITE/remote" "$last" ;;
esac
SH
cat > "$SUITE/bin/instabox" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$SUITE/insta"
verb="$1"; shift
case "$verb" in
    usage) ! flock -n "$HOME/.himmel/vm/boat-pool/instabox.lock" true || echo usage >> "$SUITE/unlocked"; if [ -f "$SUITE/usage" ]; then cat "$SUITE/usage"; [ "$(cat "$SUITE/mode")" != badusage ] || exit 1; ! grep -q '"error"' "$SUITE/usage" || exit 5; else printf '{"cost":{"allowanceUSD":20,"costUSD":5,"creditsUSD":9,"overageUSD":0,"starts":{"enforced":true,"extraStarts":"%s","nextStartUSD":0,"extraMonthUSD":0}}}\n' "$(cat "$SUITE/extra")"; fi ;;
    create) echo acquire >> "$SUITE/calls"; ! flock -n "$HOME/.himmel/vm/boat-pool/instabox.lock" true || echo create >> "$SUITE/unlocked"; [ "$(cat "$SUITE/mode")" != nocreate ] || exit 6; [ "$(cat "$SUITE/mode")" != limited ] || { mv "$SUITE/after" "$SUITE/usage"; echo 'instabox: error rate_limited: starts per day limit reached' >&2; echo '{"error":{"code":"rate_limited","message":"starts per day limit reached: all 2,500 starts","status":429,"retryAt":"2027-01-02T00:00:00Z"}}'; exit 5; }; echo '{"id":"m_t1"}' ;;
    push) echo push >> "$SUITE/calls"; flock -n "$HOME/.himmel/vm/boat-pool/instabox.lock" true || echo push >> "$SUITE/held" ;;
    exec)
        for a; do last="$a"; done
        case "$*" in
            *' -- mkdir -p '*) ;;
            *': himmel-record '*)
                boat exec m_t1 --json --timeout 600 -- bash -c "$last"
                sed 's/^bash -c /'\''bash'\'' -c /' "$SUITE/stored" > "$SUITE/stored.insta" ;;
            *) boat exec m_t1 --json --timeout 600 -- bash -c "$last" ;;
        esac ;;
    get) echo ask >> "$SUITE/calls"; echo '{"id":"m_t1","template":{"id":"agent-browser","version":"v1"}}' ;;
    history | output)
        echo ask >> "$SUITE/calls"
        [ "$verb $(cat "$SUITE/mode")" != 'output claim' ] || exit 1
        jq -cn --rawfile c "$SUITE/stored.insta" --rawfile d "$SUITE/out" --arg v "$verb" '{id: "ex_t1", machineId: "m_t1", command: $c, status: "exited", exitCode: 0, timedOut: false, truncated: false, outputTruncated: false, startedAt: "2026-12-25T10:00:00Z", endedAt: "2026-12-25T10:01:00Z", stdoutBytes: ($d | utf8bytelength)} | if $v == "history" then {commands: [.]} else . + {stdout: $d} end' ;;
    pull) echo fetch >> "$SUITE/calls"; cp -r "$SUITE/remote" "$3" ;;
    rm) echo drain >> "$SUITE/calls" ;;
esac
SH
printf '#!/bin/sh\n' > "$SUITE/bin/sleep"
chmod +x "$SUITE/bin/gh" "$SUITE/bin/boat" "$SUITE/bin/instabox" "$SUITE/bin/sleep"
export PATH="$SUITE/bin:$PATH"

limit() { jq -cn --argjson m "$1" '{kind: "instabox", org: "demo"} + if $m then {maxCredit: $m} else {} end' > "$SUITE/entry"; }
NUM=100
reset() {
    rm -rf "$SUITE/calls" "$SUITE/ghcalls" "$SUITE/out" "$SUITE/rec" "$SUITE/command" "$SUITE/count"
    : > "$SUITE/calls"
    printf '1' > "$SUITE/total"
    unset SLUG PINREF
    printf 'OPEN' > "$SUITE/state"
    printf '%s' "$HEAD40" > "$SUITE/last"
    printf '%s' "${1:-ok}" > "$SUITE/mode"
    printf '0' > "$SUITE/scan"
    printf 'feat/himmel-%s-fixture' "$NUM" > "$SUITE/branch"
    printf 'feat: [HIMMEL-%s] fixture' "$NUM" > "$SUITE/subject"
    cp "$SUITE/subject" "$SUITE/title"
    printf 'false' > "$SUITE/fork"
    printf '%s' "$BASE40" > "$SUITE/base"
    printf '%s' "$HEAD40" > "$SUITE/head"
    printf '999\n' > "$HOME/never-boat"
    printf 'fail' > "$SUITE/extra"
    rm -f "$SUITE/usage"
    limit null
    : > "$SUITE/insta"
    unset PLACE
}
run() {
    OUT="$(cd "${FROM:-$FIX}" && bash "$FIX/scripts/evidence/record-on-boat.sh" --ticket TEST-1 --pr 7 --slug "${SLUG:-fixture-org/fixture-repo}" --out "$SUITE/rec" ${PINREF:+--pin-ref "$PINREF"} ${PLACE:+--place "$PLACE"} 2>&1)"; RC=$?
}
steps() { awk '{ s = ($1 == "pool") ? $2 : $1; if (s != last) printf "%s ", s; last = s }' "$SUITE/calls"; }
head3() { printf '%s' "$OUT" | tail -3 | tr '\n' '|'; }

reset; run
if [ "$RC" -eq 0 ] && [ "$(steps)" = "scan acquire push setup run ask fetch drain " ] && [ -f "$SUITE/rec/boat.json" ] && [ -f "$SUITE/rec/after/side.json" ]; then pass "14032 S1 all right: run, ask, fetch, compare, delete"; else bad "14032 S1 (rc=$RC; steps: $(steps); got: $(head3))"; fi
grep -qE -- "--mode pr .*--boat-number" "$SUITE/command" && grep -q -- '--side mutant' "$SUITE/command" && grep -qE "^: himmel-record [0-9a-f]{32} $BASE40 $HEAD40 $BASE40 [0-9a-f]{64}\$" < <(head -n 1 "$SUITE/command") \
    && pass "14032 S1 the one command opens with the number, the commits and the data sum" || bad "14032 S1 command"
grep -qF 'releases/download/v9.9.9/gitleaks_9.9.9_linux_x64.tar.gz' "$SUITE/setup" && grep -qF "$GL_SHA " "$SUITE/setup" && grep -q 'sha256sum -c' "$SUITE/setup" \
    && pass "14032 S1 the sandbox gets the pinned secret scanner, checked by its sum" || bad "14032 S1 secret scanner"
grep -qF 'releases/download/v6.6.6/shfmt_v6.6.6_linux_amd64' "$SUITE/setup" && grep -qF "echo '$SF_SHA  himmel-rec/tool/shfmt' | sha256sum -c --quiet" "$SUITE/setup" \
    && grep -qF 'sudo install -m 0755 himmel-rec/tool/shfmt /usr/local/bin/shfmt' "$SUITE/setup" \
    && pass "14391 the sandbox gets the pinned shfmt, checked by its sum" || bad "14391 shfmt"
[ "$(cat "$SUITE/limit")" = 1200 ] && pass "13851 three sides of five minutes fit into the run on Boat" || bad "13851 limit ($(cat "$SUITE/limit"))"
reset late; run
[ "$RC" -eq 0 ] && [ "$(jq -r '.history.commands[0].status' "$SUITE/rec/boat.json")" = exited ] \
    && pass "13851 Boat's own record comes late: it is asked again until it has the end" || bad "13851 late record (rc=$RC; got: $(head3))"
reset never; run
[ "$RC" -ne 0 ] && grep -q '^EVIDENCE-REFUSED boat-unproven' <<<"$OUT" \
    && pass "13851 Boat's own record never gets the end: refused" || bad "13851 record without an end (rc=$RC; got: $(head3))"
cp "$FIX/.github/ci-image/Dockerfile" "$SUITE/Dockerfile.keep"
printf 'ARG SHFMT_VERSION=6.6.6\n' > "$FIX/.github/ci-image/Dockerfile"
reset; run
[ "$RC" -eq 2 ] && grep -q '^EVIDENCE-REFUSED tool-pin-unreadable shfmt$' <<<"$OUT" && ! grep -q '^setup$' "$SUITE/calls" \
    && pass "14391 a shfmt pin that cannot be read refuses before the setup" || bad "14391 unreadable pin (rc=$RC; got: $(head3))"
cp "$SUITE/Dockerfile.keep" "$FIX/.github/ci-image/Dockerfile"
reset; run
! grep -q 'git clone' "$SUITE/setup" && grep -qF "git fetch -q --no-tags origin $BASE40 $HEAD40 $BASE40" "$SUITE/setup" \
    && pass "14032 S1 the sandbox gets the named commits and no other branch" || bad "14032 S1 named commits"
[ "$(wc -l < "$SUITE/ghcalls")" -eq 1 ] && pass "14032 S1 the pull request is asked once" || bad "14032 S1 asked once"
[ "$(jq -r 'keys | join(",")' "$SUITE/rec/pr.json")" = baseRefOid,headRefOid,isCrossRepository,mergeCommit,number,state,title,url ] \
    && pass "14032 S1 the data file holds the eight fields" || bad "14032 S1 data file"
sed -n '/^base=/,$p' "$SUITE/setup" > "$SUITE/go.sh"
mkdir -p "$SUITE/gobin" "$SUITE/tool"
fg checkout -q -b feat/go
printf '#!/usr/bin/env bash\ngo test ./...\n' > "$FIX/scripts/evidence/drivers/test/1.sh"
fg add -A scripts/evidence/drivers && fg commit -q -m go
GOHEAD="$(fg rev-parse HEAD)"
fg checkout -q -b feat/newer-base "$BASE40"
printf 'module fixture\n\ngo 2.0.0\n' > "$FIX/core/go.mod"
fg add -A core && fg commit -q -m newer
NEWBASE="$(fg rev-parse HEAD)"
fg checkout -q feat/fixture
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "$SUITE/curls"\nwhile [ $# -gt 1 ]; do [ "$1" != -o ] || printf %%s "{\\"files\\":0}" > "$2"; shift; done\ncase "$1" in *mode=json*) printf %%s "[{\\"files\\":[{\\"filename\\":\\"go1.99.0.linux-amd64.tar.gz\\",\\"sha256\\":\\"%s\\"},{\\"filename\\":\\"go2.0.0.linux-amd64.tar.gz\\",\\"sha256\\":\\"%s\\"}]}]" > ../tool/go.json ;; esac\n' "$GL_SHA" "$GL_SHA" > "$SUITE/gobin/curl"
printf '#!/usr/bin/env bash\necho "$*" >> "$SUITE/sudos"\n' > "$SUITE/gobin/sudo"
chmod +x "$SUITE/gobin/curl" "$SUITE/gobin/sudo"
gosetup() {
    rm -f "$SUITE/curls" "$SUITE/sudos"
    local b="$BASE40"
    [ -z "${2:-}" ] || b="$2"
    (cd "$FIX" && sed "s/^base=[0-9a-f]* head=[0-9a-f]*/base=$b head=$1/" "$SUITE/go.sh" | PATH="$SUITE/gobin:$PATH" bash -e) >"$SUITE/go.log" 2>&1; GRC=$?
}
gosetup "$HEAD40"
[ -s "$SUITE/go.sh" ] && [ "$GRC" -eq 0 ] && [ ! -e "$SUITE/curls" ] && pass "14379 a change without Go fetches no Go" || bad "14379 no Go wanted (rc=$GRC)"
gosetup "$GOHEAD"
grep -q 'go.dev/dl/?mode=json' "$SUITE/curls" 2>/dev/null && grep -q 'go.dev/dl/go1.99.0.linux-amd64.tar.gz' "$SUITE/curls" && pass "14379 a driver that runs Go gets the version of the head's go.mod" || bad "14379 Go of go.mod (rc=$GRC)"
[ "$GRC" -ne 0 ] && [ ! -e "$SUITE/sudos" ] && pass "14379 a download that does not fit go.dev's sum is not unpacked" || bad "14379 wrong sum (rc=$GRC)"
gosetup "$GOHEAD" "$NEWBASE"
grep -q 'go.dev/dl/go2.0.0.linux-amd64.tar.gz' "$SUITE/curls" 2>/dev/null && pass "14379 a newer go.mod on the base decides the version" || bad "14379 newer base go.mod (rc=$GRC)"

export IMG="$SUITE/img"
fakego() {
    printf '#!/usr/bin/env bash\ncase "$*" in\n    "env GOVERSION") echo go%s ;;\n    "env GOTOOLCHAIN") sed -n "s/^GOTOOLCHAIN=//p" "$IMG/usr/local/go/go.env" ;;\n    version) echo "go version go%s" ;;\nesac\n' "$2" "$2" > "$1/bin/go"
    printf 'GOTOOLCHAIN=auto\n' > "$1/go.env"
    cp "$1/bin/go" "$1/bin/gofmt"
    chmod +x "$1/bin/go" "$1/bin/gofmt"
}
mkdir -p "$SUITE/tarball/go/bin" "$SUITE/imgbin" "$SUITE/ahead"
fakego "$SUITE/tarball/go" 1.99.0
tar -czf "$SUITE/go.tgz" -C "$SUITE/tarball" go
TGZ_SHA="$(sha256sum < "$SUITE/go.tgz" | cut -c1-64)"
printf '#!/usr/bin/env bash\nwhile [ $# -gt 1 ]; do [ "$1" != -o ] || out="$2"; shift; done\ncase "$1" in\n    *mode=json*) printf %%s "[{\\"files\\":[{\\"filename\\":\\"go1.99.0.linux-amd64.tar.gz\\",\\"sha256\\":\\"%s\\"}]}]" > "$out" ;;\n    *) cp "$SUITE/go.tgz" "$out" ;;\nesac\n' "$TGZ_SHA" > "$SUITE/imgbin/curl"
printf '#!/usr/bin/env bash\nfor a; do case "$a" in "$SUITE"/*) ;; /*) exit 97 ;; esac; done\nexec "$@"\n' > "$SUITE/imgbin/sudo"
chmod +x "$SUITE/imgbin/curl" "$SUITE/imgbin/sudo"
printf '#!/usr/bin/env bash\necho go1.23.4\n' > "$SUITE/ahead/go"
chmod +x "$SUITE/ahead/go"
imagesetup() {
    rm -rf "$IMG"
    mkdir -p "$IMG/usr/local/go/bin" "$IMG/usr/local/bin" "$IMG/opt"
    fakego "$IMG/usr/local/go" 1.23.4
    : > "$IMG/usr/local/go/left-over"
    (cd "$FIX" && sed -e "s/^base=[0-9a-f]* head=[0-9a-f]*/base=$BASE40 head=$GOHEAD/" -e "s#/usr/local#$IMG/usr/local#g" -e "s#/opt/offbox-go#$IMG/opt/offbox-go#g" "$SUITE/go.sh" \
        | PATH="${1:-}$IMG/usr/local/go/bin:$IMG/usr/local/bin:$SUITE/imgbin:$PATH" bash -e) >"$SUITE/go.log" 2>&1; GRC=$?
}
imagesetup
[ "$GRC" -eq 0 ] && grep -q '^go version go1.99.0' "$SUITE/go.log" && [ ! -e "$IMG/usr/local/go/left-over" ] \
    && pass "14379 the image's older Go ahead in the path is replaced" || bad "14379 older Go ahead (rc=$GRC; $(tail -n 2 "$SUITE/go.log" | tr '\n' '|'))"
imagesetup "$SUITE/ahead:"
[ "$GRC" -ne 0 ] && grep -qF "go-setup: wanted go1.99.0 with GOTOOLCHAIN local, found go1.23.4" "$SUITE/go.log" && grep -qF "at $SUITE/ahead/go" "$SUITE/go.log" \
    && pass "14379 a refused version check says what it wanted, found and where" || bad "14379 refusal text (rc=$GRC; $(tail -n 2 "$SUITE/go.log" | tr '\n' '|'))"

reset; PINREF=refs/remotes/origin/main; run
[ "$RC" -eq 0 ] && grep -q -- "--pin-ref $BASE40" "$SUITE/command" && pass "14032 S1 a named default pin still marks the run as a test" || bad "14032 S1 named default pin (rc=$RC; got: $(head3))"

for m in sum norecord rc media nomutant nullmedia; do
    reset "$m"; run
    if [ "$RC" -ne 0 ] && ! grep -q '^pool drain' "$SUITE/calls" && grep -q 'bx_t1' <<<"$OUT" && [ ! -e "$SUITE/rec/boat.json" ]; then pass "14032 S2 $m: no record that passes, the sandbox stays and is named"; else bad "14032 S2 $m (rc=$RC; steps: $(steps); got: $(head3))"; fi
done

reset tool; run
if [ "$RC" -eq 2 ] && grep -qx 'EVIDENCE-REFUSED tool-checksum bun' <<<"$OUT" && grep -q '^pool acquire' "$SUITE/calls" && ! grep -q '^pool drain' "$SUITE/calls" && grep -q 'bx_t1' <<<"$OUT" && [ ! -e "$SUITE/rec/boat.json" ]; then pass "14245 S2 a tool the machine refused is named, and no record is kept"; else bad "14245 S2 (rc=$RC; steps: $(steps); got: $(head3))"; fi

for p in boat instabox; do
    reset claim; PLACE="$p"; run
    if [ "$RC" -eq 2 ] && grep -qx 'EVIDENCE-REFUSED claim-mismatch side=after exit=1' <<<"$OUT" && grep -qx 'record: claim line read: fixture last line' <<<"$OUT" && ! grep -q 'boat-unproven' <<<"$OUT" && [ ! -e "$SUITE/rec/boat.json" ] && ! grep -qE '^(drain|pool drain)' "$SUITE/calls"; then pass "14558 $p: the recording's refusal and claim line are passed on"; else bad "14558 $p (rc=$RC; steps: $(steps); got: $(head3))"; fi
done

refused_before() {
    run
    if [ "$RC" -ne 0 ] && grep -q "EVIDENCE-REFUSED $2" <<<"$OUT" && ! grep -q '^pool acquire' "$SUITE/calls" && ! grep -q '^create ' "$SUITE/insta"; then pass "$1"; else bad "$1 (rc=$RC; steps: $(steps); got: $(head3))"; fi
}
reset; printf '999\n%s\n' "$NUM" > "$HOME/never-boat"; refused_before "14032 S3 a ticket on the list is refused before a sandbox is made" never-boat
LISTED=999
reset; printf 'feat/himmel-%s' "$LISTED" > "$SUITE/branch"; printf 'feat: %s' "$(echo {1000..20000})" > "$SUITE/subject"
[ "$(wc -c < "$SUITE/subject")" -gt 100000 ] || bad "14032 S3 the long subject was not written"
trap '' PIPE; refused_before "14032 S3 a listed number with much text behind it is refused while SIGPIPE is ignored" never-boat; trap - PIPE
reset; printf 'fix/something' > "$SUITE/branch"; printf 'fix: something' > "$SUITE/subject"; cp "$SUITE/subject" "$SUITE/title"; refused_before "14032 S3 a ticket that can't be told is refused" never-boat
reset; printf 'feat: [HIMMEL-%s] fixture' "$LISTED" > "$SUITE/title"; refused_before "14032 S3 a listed ticket that only the title names is refused" never-boat
reset; rm -f "$HOME/never-boat"; refused_before "14032 S3 a missing list is refused" never-boat
reset; printf 'true' > "$SUITE/fork"; refused_before "14032 S3 a fork is refused" fork-pr
reset; : > "$SUITE/state"; refused_before "14032 S3 a state that cannot be read is refused" pr-metadata-unavailable
reset; printf 'CLOSED' > "$SUITE/state"; refused_before "14032 S3 a closed pull request is refused" pr-closed
reset; printf '%s' "$BASE40" > "$SUITE/last"; refused_before "14032 S3 a commit list that does not reach the head is refused" never-boat
reset; PINREF="$(fg commit-tree "$HEAD40^{tree}" -p "$BASE40" -m "test: [HIMMEL-$LISTED] pinned")"
refused_before "14032 S3 a listed commit that only the pin brings is refused" never-boat

for p in boat instabox; do
    for rc in 125 2; do
        reset; PLACE="$p"; printf '%s' "$rc" > "$SUITE/scan"; refused_before "14607 $p: a no of the scan ($rc) ends the recording before a sandbox is made" scan-refused
        [ "$OUT" = "EVIDENCE-REFUSED scan-refused boat-pool: the reason" ] && pass "14607 $p: a no of the scan ($rc) is one line" || bad "14607 $p: one line ($rc; got: $(head3))"
    done
done
reset; run
grep -qE "^pool scan --pool record-scan --payload $SUITE/rec/stage -- .*: himmel-record " "$SUITE/calls" && pass "14607 the scan is asked about the folder and the command" || bad "14607 scan call ($(grep '^pool scan' "$SUITE/calls"))"
reset; PINREF="$(fg commit-tree "$HEAD40^{tree}" -p "$BASE40" -m "test: [HIMMEL-$NUM] pinned")"; PINNED="$PINREF"; run
[ "$RC" -eq 0 ] && grep -qF -- "--commits $BASE40..$PINNED -- " "$SUITE/calls" && pass "14607 the scan is asked about the commits of the pin" || bad "14607 pin commits (rc=$RC; got: $(head3))"

reset; printf '101' > "$SUITE/total"; run
if [ "$RC" -eq 0 ] && [ -f "$SUITE/rec/boat.json" ]; then pass "14234 101 commits with the head last: recorded"; else bad "14234 101 commits (rc=$RC; steps: $(steps); got: $(head3))"; fi
reset; printf '101' > "$SUITE/total"; printf 'feat: [HIMMEL-%s] fixture' "$LISTED" > "$SUITE/subject"
refused_before "14234 a listed ticket that only commit 101 names is refused" "never-boat this-change-may-not-go-there"
reset; printf '2' > "$SUITE/count"; refused_before "14234 a commit list shorter than the pull request's count is refused" "never-boat the-ticket-cannot-be-told"

reset stop; run
if [ "$RC" -ne 0 ] && grep -q 'bx_t1' <<<"$OUT" && ! grep -q '^pool drain' "$SUITE/calls"; then pass "14032 S4 stopped half way: the sandbox is named"; else bad "14032 S4 (rc=$RC; steps: $(steps); got: $(head3))"; fi

reset; SLUG="fixture-org/$(printf 'r%.0s' $(seq 4100))" refused_before "14032 S5 a command Boat would cut is refused before a sandbox is made" command-too-long

reset; PLACE=instabox; run
if [ "$RC" -eq 0 ] && [ "$(steps)" = "scan acquire push setup run ask fetch drain " ] && [ -f "$SUITE/rec/boat.json" ] && grep -q 'EVIDENCE-RECORDED-ON-INSTABOX' <<<"$OUT"; then pass "14032 I all right on InstaBox"; else bad "14032 I (rc=$RC; steps: $(steps); got: $(head3))"; fi
[ ! -e "$SUITE/unlocked" ] && [ ! -e "$SUITE/held" ] && pass "14728 the check and the start hold the pool's start lock, the recording does not" || bad "14728 start lock"
grep -q '^usage --org demo ' "$SUITE/insta" && grep -q '^create .*--org demo ' "$SUITE/insta" && pass "14728 the workspace of the entry is asked and used" || bad "14728 workspace ($(head -2 "$SUITE/insta"))"
grep -q '^create .*--no-vault --secrets none' "$SUITE/insta" && pass "14032 I the machine gets no vault and no secret" || bad "14032 I create flags"
grep -q 'umount /proc/sys/kernel/random/boot_id' "$SUITE/setup" && grep -q 'bubblewrap ffmpeg' "$SUITE/setup" && grep -q -- '--place instabox' "$SUITE/command" \
    && pass "14032 I setup readies the sandbox and the command names the service" || bad "14032 I setup"
reset; PLACE=instabox; printf 'on' > "$SUITE/extra"; refused_before "14032 I a start that would cost is refused" no-sandbox-available
money() { printf '{"cost":{"allowanceUSD":2,"costUSD":5,"creditsUSD":%s,"creditsUsedUSD":0,"overageUSD":%s,"starts":{"enforced":true,"extraStarts":"%s"%s%s}}}\n' "$1" "${5:-0}" "$2" "$3" "${4-,\"extraMonthUSD\":0}" > "$SUITE/usage"; }
reset; PLACE=instabox; limit 50; money 9 pay ',"nextStartUSD":1'; refused_before "14728 a start with a price is refused, with maxCredit and credit for it" no-sandbox-available
grep -q 'the next start is not free' <<<"$OUT" && pass "14728 a start with a price: the reason is named" || bad "14728 price reason (got: $(head3))"
reset; PLACE=instabox; limit 50; money 2 pay ',"nextStartUSD":0'; refused_before "14032 I credit at the reserve is refused" no-sandbox-available
reset; PLACE=instabox; limit 50; money 9 pay ',"nextStartUSD":0' ''; refused_before "14032 I a month of paid starts that cannot be read is refused" no-sandbox-available
reset; PLACE=instabox; limit 50; money 9 pay ',"nextStartUSD":0' ',"extraMonthUSD":0' 1; refused_before "14032 I a start is refused while overage is due" no-sandbox-available
used_up() { printf '{"cost":{"allowanceUSD":5,"costUSD":20,"creditsUSD":9,"creditsUsedUSD":%s,"overageUSD":15,"extraStartsUSD":16,"starts":{"enforced":true,"extraStarts":"pay","nextStartUSD":0,"extraMonthUSD":%s}}}\n' "$1" "$2" > "$SUITE/usage"; }
reset; PLACE=instabox; used_up 15 18; refused_before "14728 a used-up allowance without maxCredit is refused, with credit there" no-sandbox-available
grep -q 'bought credit is used only when maxCredit is set' <<<"$OUT" && pass "14728 the refusal names the setting" || bad "14728 setting (got: $(head3))"
reset; PLACE=instabox; rm "$SUITE/entry"; used_up 15 18; refused_before "14728 settings that cannot be read allow no bought credit" no-sandbox-available
reset; PLACE=instabox; limit 19; used_up 15 18; refused_before "14728 credit used up to maxCredit is refused" no-sandbox-available
grep -q 'reaches maxCredit' <<<"$OUT" && pass "14728 maxCredit reached is named" || bad "14728 maxCredit reason (got: $(head3))"
reset; PLACE=instabox; limit 50; used_up 15 18; run
[ "$RC" -eq 0 ] && grep -q '^create ' "$SUITE/insta" && pass "14032 I a used-up allowance with prepaid credit left starts" || bad "14032 I used-up allowance (rc=$RC; got: $(head3))"
reset; PLACE=instabox; limit 50; used_up 14 18; refused_before "14032 I overage the credit has not paid is refused" no-sandbox-available
reset; PLACE=instabox; limit 50; used_up 14.99 18; refused_before "14032 I a single unpaid cent of overage is refused" no-sandbox-available
reset; PLACE=instabox; limit 50; used_up 14.996 18; run
[ "$RC" -eq 0 ] && grep -q '^create ' "$SUITE/insta" && pass "14032 I a difference below half a cent is rounding" || bad "14032 I rounding (rc=$RC; got: $(head3))"
reset; PLACE=instabox; limit 50; used_up 15 23; refused_before "14032 I paid starts already bought use up the credit" no-sandbox-available
plan() { jq -cn '{cost: {allowanceUSD: 100, costUSD: 1.2, creditRemainingUSD: 98.8, overageUSD: 0, creditsUSD: 0, creditsUsedUSD: 9.86, remainingUSD: 99.8,
    starts: {enforced: true, extraStarts: "pay", nextStartUSD: 0, extraStartUSD: 0.05, extraDayCapUSD: 15, extraDay: 0, extraDayUSD: 0, extraMonth: 0, extraMonthUSD: 0}}}' | jq -c "$1" > "$SUITE/usage"; }
reset; PLACE=instabox; plan .; run
[ "$RC" -eq 0 ] && grep -q '^create ' "$SUITE/insta" && pass "14687 a free start uses the plan's allowance, without prepaid credit" || bad "14687 free start on the plan (rc=$RC; got: $(head3))"
reset; PLACE=instabox; limit 50; plan .; run
[ "$RC" -eq 0 ] && grep -q '^create ' "$SUITE/insta" && pass "14728 a free start on the plan runs with maxCredit too" || bad "14728 plan with maxCredit (rc=$RC; got: $(head3))"
for why in '.cost.costUSD = 98' '.cost.costUSD = 98.1 | .cost.creditsUSD = 0.1' '.cost.costUSD = 100' '.cost.starts.nextStartUSD = 0.05' 'del(.cost.starts.nextStartUSD)' \
    '.cost.starts.nextStartUSD = "0"' '.cost.overageUSD = 0.1' '.cost.starts.extraDayUSD = 16' '.cost.remainingUSD = 2' '.cost.remainingUSD = "9"' '.cost.remainingUSD = false' \
    '.cost.remainingUSD = 2.1 | .cost.extraStartsUSD = 0 | .cost.starts.extraMonthUSD = 0.15'; do
    reset; PLACE=instabox; plan "$why"; refused_before "14687 on the plan, refused: $why" no-sandbox-available
done
full='.cost.starts |= (.extraStarts = "fail" | .nextStartUSD = null | .windows = [{window: "day", used: 2500, included: 2500, max: 2500, freesAt: "2027-01-02T00:00:00Z"}])'
starts="record-on-boat: InstaBox: the included starts for today are used up; new ones from 2027-01-02 00:00:00 UTC"
reset; PLACE=instabox; plan "$full"; refused_before "14689 used-up starts are refused" no-sandbox-available
grep -qxF "$starts" <<<"$OUT" && pass "14689 used-up starts are named, with the time new ones come" || bad "14689 reason (got: $(head3))"
reset; PLACE=instabox; plan '.cost.costUSD = 100'; run
! grep -q 'included starts' <<<"$OUT" && pass "14689 a used-up allowance is not called used-up starts" || bad "14689 other reason (got: $(head3))"
reset badusage; PLACE=instabox; plan .; refused_before "14689 a usage answer that ended in an error is refused" no-sandbox-available
reset limited; PLACE=instabox; plan "$full"; mv "$SUITE/usage" "$SUITE/after"; plan .; run
[ "$RC" -ne 0 ] && grep -qxF "$starts" <<<"$OUT" && ! grep -q '^pool acquire' "$SUITE/calls" && pass "14689 a start InstaBox refuses is named too, and Boat is not asked" || bad "14689 refused start (rc=$RC; got: $(head3))"
reset limited; PLACE=instabox; plan .; echo '{"error":{"code":"rate_limited","retryAt":"2027-01-01T09:09:09Z"}}' >"$SUITE/after"; run
[ "$RC" -ne 0 ] && grep -qxF "$starts" <<<"$OUT" && pass "14689 a refused start is named from the refusal itself when the usage cannot be read" || bad "14689 refused start, no usage (rc=$RC; got: $(head3))"
reset; PLACE=instabox; limit 50; money 9 pay ''; refused_before "14032 I a paid start without a price is refused" no-sandbox-available
reset; PLACE=instabox; limit 50; money 9 fail ',"nextStartUSD":1'; refused_before "14032 I a priced start is refused where extra starts fail" no-sandbox-available
printf 'echo instabox\n' > "$FIX/scripts/lib/vm-places.sh"
reset; run
[ "$RC" -eq 0 ] && grep -q '^create ' "$SUITE/insta" && pass "14032 I the user's setting chooses the service" || bad "14032 I setting (rc=$RC; got: $(head3))"
printf 'exit 2\n' > "$FIX/scripts/lib/vm-places.sh"
reset; refused_before "14032 I a setting that cannot be read is refused" places-unreadable
rm "$FIX/scripts/lib/vm-places.sh"
reset; FROM="$SUITE"; run; FROM=""
[ "$RC" -eq 0 ] && grep -q '^pool drain' "$SUITE/calls" && pass "14032 S1 from another folder the sandbox is deleted" || bad "14032 S1 another folder (rc=$RC; steps: $(steps); got: $(head3))"
reset nocreate; PLACE=instabox; run
[ "$RC" -ne 0 ] && grep -q 'instabox rm ev-' <<<"$OUT" && pass "14032 I a create that gives no id names the sandbox" || bad "14032 I failed create (rc=$RC; got: $(head3))"

printf '%s passed, %s failed, 0 skipped\n' "$P" "$FAILN"
[ "$FAILN" -eq 0 ] && [ "$P" -gt 1 ]
