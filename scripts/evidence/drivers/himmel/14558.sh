#!/usr/bin/env bash
# feature: evidence
# evidence: a recording refused on InstaBox ends with that refusal and the claim line it read, not with boat-unproven no-output.
# verify: fix
# mutate: scripts/evidence/record-on-boat.sh::    refuse "$reason"
# not-shown: a real InstaBox machine and a real GitHub pull request; gh and instabox here are fixtures.
# shellcheck disable=SC2016
set -u
umask 022
tree="$PWD"
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
d="$(mktemp -d "${TMPDIR:?}/ev-14558.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$d"' EXIT
r="$d/repo"
export HOME="$d/home" D="$d"
mkdir -p "$HOME" "$d/bin" "$r/scripts/evidence" "$r/scripts/lib" "$r/scripts/vm/boat" "$r/scripts/vm/google" "$r/scripts/vm/ci-runner" "$r/.github/ci-image" || fail setup
cp "$tree/scripts/evidence/record-on-boat.sh" "$tree/scripts/evidence/compose.mjs" "$tree/scripts/evidence/instabox-usage.jq" "$r/scripts/evidence/" || fail copy
cp "$tree/scripts/lib/prim.sh" "$r/scripts/lib/" || fail copy
printf 'exit 0\n' >"$r/scripts/vm/boat/boat-pool.sh"
printf '#!/bin/sh\necho 999\n' >"$r/scripts/vm/google/google-pool.sh"
sum="$(printf 'a%.0s' $(seq 64))"
printf 'GITLEAKS_VERSION=9.9.9\nGITLEAKS_SHA256=%s\nNODE_VERSION=7.7.7\nNODE_SHA256=%s\nBUN_VERSION=8.8.8\nBUN_SHA256=%s\n' "$sum" "$sum" "$sum" >"$r/scripts/vm/ci-runner/check25-tools.sh"
printf 'ARG SHFMT_VERSION=6.6.6\nARG SHFMT_SHA256=%s\n' "$sum" >"$r/.github/ci-image/Dockerfile"
g() { git -C "$r" -c user.name=t -c user.email=t "$@"; }
{ git -C "$d" init -q -b main repo && g add -A && g commit -q -m base && g update-ref refs/remotes/origin/main HEAD; } || fail "no fixture repository"
export SHA
SHA="$(g rev-parse HEAD)" || fail "no fixture commit"

cat >"$d/bin/gh" <<'SH'
#!/usr/bin/env bash
n=100
title="fix: [HIMMEL-$n] fixture"
case "$*" in
    "pr view "*) jq -cn --arg s "$SHA" --arg t "$title" --arg b "fix/himmel-$n" '{number: 7, url: "u", state: "OPEN", isCrossRepository: false, baseRefOid: $s, headRefOid: $s, mergeCommit: null, title: $t, headRefName: $b}' ;;
    *"/commits?"*) jq -cn --arg s "$SHA" --arg t "$title" '[{sha: $s, commit: {message: $t}}]' ;;
    *) echo '{"commits":1}' ;;
esac
SH
cat >"$d/bin/instabox" <<'SH'
#!/usr/bin/env bash
verb="$1"
for last; do :; done
case "$verb" in
    usage) echo '{"cost":{"allowanceUSD":9,"costUSD":0,"creditsUSD":9,"overageUSD":0,"starts":{"enforced":true,"extraStarts":"fail","nextStartUSD":0,"extraMonthUSD":0}}}' ;;
    create) echo '{"id":"m_t1"}' ;;
    exec)
        case "$last" in
            *': himmel-record '*)
                q="'\\''"
                printf "'bash' -c '%s'" "${last//\'/$q}" >"$D/stored"
                jq -cn '{exitCode: 1, stderr: "EVIDENCE-RECORDED side=before claim=fails\nEVIDENCE-REFUSED claim-mismatch side=after exit=1\nrecord: claim line read: EVIDENCE-CLAIM fails: fixture\n"}'
                exit 1 ;;
            *) echo '{"exitCode":0}' ;;
        esac ;;
    get) echo '{"id":"m_t1"}' ;;
    history) jq -cn --rawfile c "$D/stored" '{commands: [{id: "ex_t1", command: $c}]}' ;;
    output) exit 1 ;;
esac
SH
chmod +x "$d/bin/gh" "$d/bin/instabox" || fail "cannot mark the fixtures"

out="$(cd "$r" && PATH="$d/bin:$PATH" bash scripts/evidence/record-on-boat.sh --ticket TEST-1 --pr 7 --slug fixture-org/fixture-repo --out "$d/rec" --place instabox 2>&1)"
rc=$?
shown="$(printf '%s\n' "$out" | grep -E '^(EVIDENCE-|record: claim line read)')"
printf 'exit %s\n%s\n' "$rc" "$shown"
grep -qx 'EVIDENCE-REFUSED claim-mismatch side=after exit=1' <<<"$shown" || fail "the recording's refusal is not passed on"
grep -qx 'record: claim line read: EVIDENCE-CLAIM fails: fixture' <<<"$shown" || fail "the claim line is not shown"
[ "$rc" = 2 ] || fail "the exit code is $rc"
echo "EVIDENCE-CLAIM holds"
